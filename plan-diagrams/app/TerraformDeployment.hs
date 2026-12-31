{-# LANGUAGE OverloadedStrings #-}

module TerraformDeployment (TerraformScope(..), terraformDeployment) where

import C4 (c4Include, macro, quoted, relationship, terraformAddress, terraformIdentifier)
import Control.Monad (unless)
import Data.Aeson (FromJSON(..), Value(..), object, withObject, (.:), (.:?), (.!=), (.=))
import qualified Data.Aeson.Key as K
import qualified Data.Aeson.KeyMap as KM
import Data.Aeson.Types (Parser, parseEither)
import qualified Data.ByteString as B
import Data.Char (isDigit)
import qualified Data.Map.Strict as M
import qualified Data.Set as S
import SequenceSyntax (token)
import System.FilePath (isRelative, splitDirectories)
import System.IO (IOMode(ReadMode), withBinaryFile)
import System.IO.Error (catchIOError)
import Verification.Cabal.JSON (uniqueJSON)

data TerraformScope = TerraformScope String [FilePath] deriving Eq
data Capture = Capture Int String TerraformScope Plan
data Plan = Plan String [Planned] [Configuration] Int
data Planned = Planned String String (S.Set String) Unknown
data Unknown = EntirelyUnknown | UnknownFields (S.Set String)
data Configuration = Configuration String [String] [(String, [String])]
data EvidenceLink = Explicit | Expression String String deriving (Eq, Ord)

instance FromJSON Capture where
  parseJSON = withObject "Terraform capture" $ \o ->
    Capture <$> o .: "schema" <*> o .: "checkoutRevision" <*>
      (TerraformScope <$> o .: "configuration" <*> o .: "files") <*> o .: "plan"

instance FromJSON Plan where
  parseJSON = withObject "Terraform plan" $ \o -> do
    format <- o .: "format_version"
    errored <- o .:? "errored" .!= False
    complete <- o .:? "complete" .!= True
    unless (supported format && not errored && complete) (fail "Expected a complete format-1 Terraform plan")
    o .: "planned_values" >>= withObject "planned values" (\_ -> pure ())
    changes <- (o .:? "resource_changes" .!= []) >>= traverse parseChange
    declarations <- o .: "configuration" >>= withObject "configuration" (\config ->
      config .: "root_module" >>= withObject "root module" (\root ->
        (root .:? "resources" .!= []) >>= traverse parseConfiguration))
    pure (Plan format [change | Just change <- changes] [config | Just config <- declarations]
      (length [() | Nothing <- changes]))
    where
      supported ('1':'.':minor) = not (null minor) && all isDigit minor
      supported _ = False

parseChange :: Value -> Parser (Maybe Planned)
parseChange = withObject "resource change" $ \o -> do
  address <- o .: "address"
  mode <- o .: "mode"
  if mode /= ("managed" :: String) || not (terraformAddress address)
    then pure Nothing
    else o .: "change" >>= withObject "planned change" (\change -> do
      actions <- change .: "actions" :: Parser [String]
      let action = case actions of
            ["create"] -> Just "create"
            ["update"] -> Just "update"
            ["no-op"] -> Just "no-op"
            ["delete","create"] -> Just "replace"
            ["create","delete"] -> Just "replace"
            _ -> Nothing
      traverse (\operation -> do
        after <- change .:? "after" .!= (KM.empty :: KM.KeyMap Value)
        unknown <- change .:? "after_unknown" .!= Object KM.empty
        Planned address operation (S.fromList (map K.toString (KM.keys after))) <$> parseUnknown unknown) action)

parseUnknown :: Value -> Parser Unknown
parseUnknown (Bool True) = pure EntirelyUnknown
parseUnknown (Object fields) = do
  markers <- traverse containsUnknown fields
  pure (UnknownFields (S.fromList [K.toString key | (key,True) <- KM.toList markers]))
parseUnknown (Bool False) = pure (UnknownFields S.empty)
parseUnknown _ = fail "Invalid after_unknown mask"

containsUnknown :: Value -> Parser Bool
containsUnknown (Bool marker) = pure marker
containsUnknown (Object fields) = or <$> traverse containsUnknown fields
containsUnknown (Array fields) = or <$> traverse containsUnknown fields
containsUnknown Null = pure False
containsUnknown _ = fail "Invalid after_unknown marker"

parseConfiguration :: Value -> Parser (Maybe Configuration)
parseConfiguration = withObject "configured resource" $ \o -> do
  address <- o .: "address"
  mode <- o .: "mode"
  if mode /= ("managed" :: String) || not (terraformAddress address)
    then pure Nothing
    else do
      dependencies <- o .:? "depends_on" .!= []
      expressions <- o .:? "expressions" .!= KM.empty
      references <- traverse parseExpression expressions
      pure (Just (Configuration address dependencies
        [(K.toString key, refs) | (key,refs) <- KM.toList references, terraformIdentifier (K.toString key)]))
  where
    parseExpression (Object fields) = fields .:? "references" .!= []
    parseExpression _ = pure []

referenceTarget :: String -> Maybe String
referenceTarget value = case break (== '.') value of
  (kind,'.':rest) -> case break (== '.') rest of
    (name,suffix) | terraformIdentifier kind && terraformIdentifier name && validSuffix suffix &&
                    notElem kind ["var","local","data","module","path","terraform","count","each","self"] ->
      Just (kind ++ "." ++ name)
    _ -> Nothing
  _ -> Nothing
  where
    validSuffix "" = True
    validSuffix ('.':rest) = case break (== '.') rest of
      (name,suffix) -> terraformIdentifier name && validSuffix suffix
    validSuffix _ = False

valueStatus :: Planned -> String -> String
valueStatus (Planned _ _ _ EntirelyUnknown) _ = "unknown-after-apply"
valueStatus (Planned _ _ known (UnknownFields fields)) attribute
  | S.member attribute fields = "unknown-after-apply"
  | S.member attribute known = "known"
  | otherwise = "unavailable"

terraformDeployment :: FilePath -> String -> TerraformScope -> IO (Value, Maybe String)
terraformDeployment path revision expected@(TerraformScope config files) = do
  bytes <- withBinaryFile path ReadMode (\handle -> B.hGet handle (2 * 1024 * 1024 + 1))
    `catchIOError` \_ -> fail "Cannot read required Terraform capture"
  unless (B.length bytes <= 2 * 1024 * 1024) (fail "Terraform capture exceeds 2 MiB")
  Capture schema captured scope (Plan format changes declarations skipped) <-
    either (const (fail "Invalid, incomplete or unsupported Terraform plan capture")) pure
      (uniqueJSON bytes >>= parseEither parseJSON)
  unless (schema == 1 && captured == revision && scope == expected && token config &&
          not (null files) && all relativeSource files)
    (fail "Terraform capture does not match the requested checkout, configuration or files")
  let planned = M.fromList [(address, change) | change@(Planned address _ _ _) <- changes]
      configured = S.fromList [address | Configuration address _ _ <- declarations]
  unless (M.size planned == length changes && S.size configured == length declarations)
    (fail "Duplicate Terraform resource address")
  let aliases = M.fromAscList (zip (M.keys planned) ["c" ++ show n | n <- [1 :: Int ..]])
      alias address = aliases M.! address
      links = S.fromList
        [(from,to,claim) | Configuration from dependencies expressions <- declarations,
         Just change <- [M.lookup from planned],
         (raw,claim) <- [(ref,Explicit) | ref <- dependencies] ++
           [(ref,Expression attribute (valueStatus change attribute)) | (attribute,refs) <- expressions, ref <- refs],
         Just to <- [referenceTarget raw], from /= to, M.member to planned]
      kind Explicit = "provisioning-dependency" :: String
      kind (Expression _ _) = "configuration-reference"
      sourceRef Explicit = ["depends_on"]
      sourceRef (Expression attribute _) = ["expressions",attribute,"references"]
      sharedContext from claim = object ["resource" .= from, "path" .= sourceRef claim]
      relation (from,to,claim) = object
        (["from" .= from, "to" .= to, "kind" .= kind claim, "source" .= sharedContext from claim] ++
         ["valueStatus" .= status | Expression _ status <- [claim]])
      count EntirelyUnknown = Nothing
      count (UnknownFields fields) = Just (S.size fields)
      resource (Planned address action _ unknown) = object
        ["address" .= address, "alias" .= alias address, "action" .= action,
         "unknownAttributeCount" .= count unknown, "allAttributesUnknown" .= (count unknown == Nothing)]
      omission reason fields = object (("reason" .= (reason :: String)):fields)
      evidence = object ["schema" .= (1 :: Int), "kind" .= ("c4-terraform" :: String),
        "scope" .= ("planned-provisioning" :: String), "configuration" .= config,
        "checkoutRevision" .= revision, "formatVersion" .= format, "files" .= files,
        "resources" .= map resource (M.elems planned), "relationships" .= map relation (S.toAscList links),
        "omissions" .= ([omission "unsupported-or-removed-resources" ["count" .= skipped] | skipped > 0] ++
                        [omission "no-supported-planned-resources" [] | M.null planned])]
      node (Planned address action _ unknown) = macro "Deployment_Node"
        [alias address, quoted address, quoted "Terraform resource",
         quoted (action ++ " / unknown fields " ++ maybe "all" show (count unknown))]
      diagramLinks = S.fromList [(from,to,kind claim) | (from,to,claim) <- S.toAscList links]
      line (from,to,claim) = relationship (alias from) (alias to)
        (if claim == "configuration-reference" then "Configuration reference" else "Provisioning dependency")
        "Terraform plan"
      diagram = unlines (["@startuml",c4Include "c4-terraform","title Terraform / " ++ config] ++
                 map node (M.elems planned) ++ map line (S.toAscList diagramLinks) ++ ["@enduml"])
  pure (evidence, if M.null planned then Nothing else Just diagram)

relativeSource :: FilePath -> Bool
relativeSource path = not (null path) && isRelative path &&
  all (\part -> token part && part /= "." && part /= "..") (splitDirectories path)
