{-# LANGUAGE OverloadedStrings #-}

module ComposeDeployment (ComposeScope(..), composeDeployment) where

import C4 (c4Include, composeConditions, composeIdentifier, imageReference, macro, quoted, relationship)
import Control.Monad (unless)
import Data.Aeson (FromJSON(..), Value, object, withObject, (.:), (.:?), (.!=), (.=))
import Data.Aeson.Types (parseEither)
import qualified Data.ByteString as B
import qualified Data.Map.Strict as M
import qualified Data.Set as S
import SequenceSyntax (token)
import System.FilePath (isRelative, splitDirectories)
import System.IO (IOMode(ReadMode), withBinaryFile)
import System.IO.Error (catchIOError)
import Verification.Cabal.JSON (uniqueJSON)

data ComposeScope = ComposeScope String [String] [FilePath]
data Capture = Capture Int String ComposeScope Model
data Model = Model String (M.Map String Service)
data Service = Service (Maybe String) [String] (M.Map String Startup)
data Startup = Startup String Bool

instance FromJSON Capture where
  parseJSON = withObject "Compose capture" $ \o ->
    Capture <$> o .: "schema" <*> o .: "checkoutRevision" <*>
      (ComposeScope <$> o .: "configuration" <*> o .: "profiles" <*> o .: "files") <*> o .: "model"

instance FromJSON Model where
  parseJSON = withObject "resolved Compose model" $ \o -> Model <$> o .: "name" <*> o .: "services"

instance FromJSON Service where
  parseJSON = withObject "resolved Compose service" $ \o ->
    Service <$> o .:? "image" <*> (o .:? "profiles" .!= []) <*> (o .:? "depends_on" .!= M.empty)

instance FromJSON Startup where
  parseJSON = withObject "normalized Compose startup dependency" $ \o ->
    Startup <$> o .: "condition" <*> (o .:? "required" .!= True)

composeDeployment :: FilePath -> String -> ComposeScope -> IO (Value, Maybe String)
composeDeployment path revision (ComposeScope configuration profiles files) = do
  bytes <- withBinaryFile path ReadMode (\handle -> B.hGet handle (2 * 1024 * 1024 + 1))
    `catchIOError` \_ -> fail "Cannot read required Compose capture"
  unless (B.length bytes <= 2 * 1024 * 1024) (fail "Compose capture exceeds 2 MiB")
  Capture schema captured (ComposeScope observedConfig observedProfiles observedFiles) (Model name services) <-
    either (const (fail "Invalid resolved Compose capture")) pure (uniqueJSON bytes >>= parseEither parseJSON)
  let selected = S.fromList profiles
      startup = [(from,to,condition,required) | (from, Service _ _ dependencies) <- M.toAscList services,
                 (to, Startup condition required) <- M.toAscList dependencies]
      active (Service image assigned _) =
        maybe True imageReference image && validProfiles assigned &&
        (null assigned || not (S.disjoint selected (S.fromList assigned)))
      validStartup (from,to,condition,required) = from /= to && composeIdentifier to &&
        elem condition composeConditions && (not required || M.member to services)
  unless (schema == 1 && captured == revision && observedConfig == configuration &&
          validProfiles profiles && validProfiles observedProfiles &&
          S.fromList observedProfiles == selected && not (null files) && all relativeSource files &&
          observedFiles == files && token configuration)
    (fail "Compose capture does not match the requested checkout, files or profiles")
  unless (token name && composeIdentifier name && all composeIdentifier (M.keys services) && all active (M.elems services) &&
          all validStartup startup)
    (fail "Invalid Compose service, image, profile or startup dependency")
  let aliases = M.fromAscList (zip (M.keys services) ["c" ++ show n | n <- [1 :: Int ..]])
      alias service = aliases M.! service
      present (_,to,_,_) = M.member to services
      reference from to = ["services",from,"depends_on",to]
      startupEvidence (from,to,condition,required) = object
        ["from" .= from, "to" .= to, "kind" .= ("startup-dependency" :: String),
         "condition" .= condition, "required" .= required, "source" .= reference from to]
      serviceEvidence (service, Service image assigned _) = object
        ["id" .= service, "alias" .= alias service, "profiles" .= S.fromList assigned,
         "source" .= ["services",service], "image" .=
           fmap (\imageRef -> object ["reference" .= imageRef, "source" .= ["services",service,"image"]]) image]
      omissions =
        [object ["reason" .= ("optional-dependency-absent" :: String), "from" .= from, "to" .= to,
                 "condition" .= condition, "source" .= reference from to] |
          edge@(from,to,condition,_) <- startup, not (present edge)] ++
        [object ["reason" .= ("no-active-services" :: String)] | M.null services]
      graph = object ["schema" .= (1 :: Int), "kind" .= ("c4-compose" :: String),
        "scope" .= ("declared-deployment" :: String), "configuration" .= configuration,
        "checkoutRevision" .= revision, "project" .= name, "profiles" .= selected, "files" .= files,
        "services" .= map serviceEvidence (M.toAscList services), "relationships" .= map startupEvidence (filter present startup),
        "omissions" .= omissions]
      node (service, Service image _ _) = macro "Deployment_Node"
        ([alias service, quoted service, quoted "Compose service"] ++ maybe [] (\ref -> [quoted ("Image " ++ ref)]) image)
      link (from,to,condition,required) = relationship (alias from) (alias to) ("Startup " ++ condition)
        (if required then "Required" else "Optional")
      diagram = unlines (["@startuml",c4Include "c4-compose","title " ++ name ++ " / " ++ configuration] ++
        map node (M.toAscList services) ++ map link (filter present startup) ++ ["@enduml"])
  pure (graph, if M.null services then Nothing else Just diagram)

validProfiles :: [String] -> Bool
validProfiles profiles = all composeIdentifier profiles && length profiles == S.size (S.fromList profiles)

relativeSource :: FilePath -> Bool
relativeSource path = not (null path) && isRelative path &&
  all (\part -> token part && part /= "." && part /= "..") (splitDirectories path)
