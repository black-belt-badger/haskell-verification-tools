{-# LANGUAGE OverloadedStrings #-}

module ComposeDeployment (ComposeScope(..), composeDeployment, composeContext) where

import C4 (c4Include, composeConditions, composeIdentifier, contextIdentifier, imageReference, macro, quoted, relationship)
import Control.Monad (unless)
import Data.Aeson (FromJSON(..), Object, Value, object, withObject, (.:), (.:?), (.!=), (.=))
import Data.Aeson.Types (Pair, parseEither)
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
data Service = Service (Maybe String) [String] (M.Map String Startup) Object
data Startup = Startup String Bool
data ContextService = ContextService (Maybe String) [String]

instance FromJSON Capture where
  parseJSON = withObject "Compose capture" $ \o ->
    Capture <$> o .: "schema" <*> o .: "checkoutRevision" <*>
      (ComposeScope <$> o .: "configuration" <*> o .: "profiles" <*> o .: "files") <*> o .: "model"

instance FromJSON Model where
  parseJSON = withObject "resolved Compose model" $ \o -> Model <$> o .: "name" <*> o .: "services"

instance FromJSON Service where
  parseJSON = withObject "resolved Compose service" $ \o ->
    Service <$> o .:? "image" <*> (o .:? "profiles" .!= []) <*> (o .:? "depends_on" .!= M.empty) <*> pure o

instance FromJSON Startup where
  parseJSON = withObject "normalized Compose startup dependency" $ \o ->
    Startup <$> o .: "condition" <*> (o .:? "required" .!= True)

readCompose :: FilePath -> String -> ComposeScope -> IO Model
readCompose path revision (ComposeScope configuration profiles files) = do
  bytes <- withBinaryFile path ReadMode (\handle -> B.hGet handle (2 * 1024 * 1024 + 1))
    `catchIOError` \_ -> fail "Cannot read required Compose capture"
  unless (B.length bytes <= 2 * 1024 * 1024) (fail "Compose capture exceeds 2 MiB")
  Capture schema captured (ComposeScope observedConfig observedProfiles observedFiles) model@(Model name services) <-
    either (const (fail "Invalid resolved Compose capture")) pure (uniqueJSON bytes >>= parseEither parseJSON)
  let selected = S.fromList profiles
      active (Service image assigned _ _) =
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
          all validStartup (startupEdges services))
    (fail "Invalid Compose service, image, profile or startup dependency")
  pure model

startupEdges :: M.Map String Service -> [(String,String,String,Bool)]
startupEdges services =
  [(from,to,condition,required) | (from, Service _ _ dependencies _) <- M.toAscList services,
   (to, Startup condition required) <- M.toAscList dependencies]

composeDeployment :: FilePath -> String -> ComposeScope -> IO (Value, Maybe String)
composeDeployment path revision scope@(ComposeScope configuration profiles files) = do
  Model name services <- readCompose path revision scope
  let startup = startupEdges services
      aliases = M.fromAscList (zip (M.keys services) ["c" ++ show n | n <- [1 :: Int ..]])
      alias service = aliases M.! service
      present (_,to,_,_) = M.member to services
      reference from to = ["services",from,"depends_on",to]
      startupEvidence (from,to,condition,required) = object
        ["from" .= from, "to" .= to, "kind" .= ("startup-dependency" :: String),
         "condition" .= condition, "required" .= required, "source" .= reference from to]
      serviceEvidence (service, Service image assigned _ _) = object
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
        "checkoutRevision" .= revision, "project" .= name, "profiles" .= S.fromList profiles, "files" .= files,
        "services" .= map serviceEvidence (M.toAscList services), "relationships" .= map startupEvidence (filter present startup),
        "omissions" .= omissions]
      node (service, Service image _ _ _) = macro "Deployment_Node"
        ([alias service, quoted service, quoted "Compose service"] ++ maybe [] (\ref -> [quoted ("Image " ++ ref)]) image)
      link (from,to,condition,required) = relationship (alias from) (alias to) ("Startup " ++ condition)
        (if required then "Required" else "Optional")
      diagram = unlines (["@startuml",c4Include "c4-compose","title " ++ name ++ " / " ++ configuration] ++
        map node (M.toAscList services) ++ map link (filter present startup) ++ ["@enduml"])
  pure (graph, if M.null services then Nothing else Just diagram)

composeContext :: String -> Maybe (FilePath, ComposeScope) -> IO (Value, Maybe String)
composeContext revision Nothing = pure (contextEvidence revision [] [] [] [omission "no-system-boundary"], Nothing)
composeContext revision (Just (path, scope@(ComposeScope configuration profiles files))) = do
  Model name services <- readCompose path revision scope
  let readService (Service _ _ _ fields) = ContextService <$> fields .:? "container_name" <*>
        (fields .:? "external_links" .!= [])
  configured <- either (const (fail "Invalid Compose context declarations")) pure
    (parseEither (traverse readService) services)
  let internal = S.fromList (name : M.keys services ++ [container | ContextService (Just container) _ <- M.elems configured])
      links = [(service,index,entry) | (service,ContextService _ entries) <- M.toAscList configured,
               (index,entry) <- zip [0 :: Int ..] entries]
  unless (all contextIdentifier (S.toList internal) && length links <= 64)
    (fail "Invalid or oversized Compose context declarations")
  bindings <- traverse parseLink links
  let aliases = M.fromListWith S.union [((service,alias),S.singleton target) |
                 (service,_,target,alias) <- bindings]
      reason :: (String, Int, String, String) -> Maybe String
      reason (service,_,target,alias)
        | S.member target internal = Just "target-matches-project-identity"
        | maybe False ((> 1) . S.size) (M.lookup (service,alias) aliases) = Just "ambiguous-external-link-alias"
        | otherwise = Nothing
      source service index = ["model","services",service,"external_links",show index]
      external = M.fromListWith (flip (++))
        [(target,[object ["service" .= service,"alias" .= alias,"source" .= source service index]]) |
         binding@(service,index,target,alias) <- bindings, reason binding == Nothing]
      context = ["configuration" .= configuration,"profiles" .= S.fromList profiles,"files" .= files,
                 "system" .= object ["id" .= name,"source" .= (["model","name"] :: [String])]]
      peers = [object ["id" .= target] | target <- M.keys external]
      edges = [object ["from" .= name,"to" .= target,"kind" .= ("declared-external-link" :: String),
                       "declaredIn" .= declarations] | (target,declarations) <- M.toAscList external]
      omissions = [omission "no-distinct-external-link" | M.null external] ++
        [object ["reason" .= why,"source" .= source service index] |
         binding@(service,index,_,_) <- bindings, Just why <- [reason binding]]
      numbered = zip (M.keys external) ["c" ++ show n | n <- [2 :: Int ..]]
      diagram = unlines (["@startuml",c4Include "c4-context","title " ++ name ++ " / " ++ configuration,
         macro "System" ["c1",quoted name,quoted "Compose project"]] ++
         [macro "System_Ext" [alias,quoted target,quoted "External Compose link target"] | (target,alias) <- numbered] ++
         [relationship "c1" alias "Declares external link" "Compose configuration" | (_,alias) <- numbered] ++ ["@enduml"])
  pure (contextEvidence revision context peers edges omissions, if M.null external then Nothing else Just diagram)
  where
    parseLink (service,index,entry) = do
      let (target,suffix) = break (== ':') entry
          alias = case suffix of { [] -> target; _:value -> value }
      unless (all contextIdentifier [target,alias]) (fail "Invalid Compose external link identifier")
      pure (service,index,target,alias)

contextEvidence :: String -> [Pair] -> [Value] -> [Value] -> [Value] -> Value
contextEvidence revision context peers edges omissions = object
  (["schema" .= (1 :: Int),"kind" .= ("c4-context" :: String),"scope" .= ("declared-system-context" :: String),
    "checkoutRevision" .= revision,"externalParticipants" .= peers,"relationships" .= edges,"omissions" .= omissions] ++ context)

omission :: String -> Value
omission reason = object ["reason" .= reason]

validProfiles :: [String] -> Bool
validProfiles profiles = all composeIdentifier profiles && length profiles == S.size (S.fromList profiles)

relativeSource :: FilePath -> Bool
relativeSource path = not (null path) && isRelative path &&
  all (\part -> token part && part /= "." && part /= "..") (splitDirectories path)
