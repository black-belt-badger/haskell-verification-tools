{-# LANGUAGE OverloadedStrings #-}

module Build (Input(..), ComponentInput(..), Destination(..), buildViews) where

import C4 (C4View(..), c4Source)
import ComposeDeployment (ComposeScope(..))
import Control.Monad (forM, unless, when)
import Data.Aeson (FromJSON(..), Value(..), encode, object, withObject, (.:), (.:?), (.=))
import qualified Data.Aeson.KeyMap as KM
import Data.Aeson.Types (Parser, parseEither)
import qualified Data.ByteString as B
import qualified Data.ByteString.Lazy as L
import Data.Char (isHexDigit)
import Data.List (sortOn)
import qualified Data.Set as S
import Data.Version (showVersion)
import KubernetesDeployment (KubernetesScope(..))
import qualified Paths_plan_diagrams as Package
import Publication (Publication, Scope(Repository), withPublication)
import SequenceSyntax (token)
import Svg (renderSvg)
import System.Directory (canonicalizePath, createDirectory, doesFileExist, doesPathExist, pathIsSymbolicLink, removePathForcibly, renameDirectory)
import System.Environment (getEnvironment)
import System.Exit (ExitCode(ExitSuccess), die, exitWith)
import System.FilePath ((</>), dropTrailingPathSeparator, isRelative, splitDirectories, takeBaseName, takeDirectory, takeFileName)
import System.IO (IOMode(ReadMode), withBinaryFile)
import System.IO.Error (catchIOError, isDoesNotExistError)
import System.IO.Temp (withTempDirectory)
import System.Process (CreateProcess(..), proc, waitForProcess, withCreateProcess)
import TerraformDeployment (TerraformScope(..))
import Verification.Cabal.JSON (uniqueJSON)
import Verification.Cabal.Plan (sha256)

data Recipe = Recipe Int [View] (Maybe String)
data View = View String Input
data Input
  = Dependencies ComponentInput
  | Modules ComponentInput FilePath FilePath
  | Sequence FilePath String
  | C4 C4View (Maybe (FilePath, String))
  | Components (Maybe (FilePath, String, String))
  | ComposeDeployment FilePath ComposeScope
  | ComposeContext (Maybe (FilePath, ComposeScope))
  | KubernetesDeployment FilePath KubernetesScope
  | TerraformDeployment FilePath TerraformScope
  | ImageJoins FilePath FilePath KubernetesScope String
data ComponentInput = ComponentInput FilePath String String String
data Destination = Fresh FilePath | Versioned Publication

instance FromJSON Recipe where
  parseJSON = withObject "diagram build recipe" $ \o -> do
    unless (all (\key -> elem key ["schema","views","sourceRevision"]) (KM.keys o)) (fail "Unexpected recipe fields")
    Recipe <$> o .: "schema" <*> o .: "views" <*> o .:? "sourceRevision"

instance FromJSON View where
  parseJSON = withObject "diagram build view" $ \o -> do
    name <- o .: "name"
    kind <- o .: "kind" :: Parser String
    let parse count input = do
          unless (KM.size o == count) (fail "Unexpected view fields")
          View name <$> input
        component = ComponentInput <$> o .: "plan" <*> o .: "package" <*> o .: "component" <*> o .: "configuration"
        capture = (,) <$> o .: "transcript" <*> o .: "run"
        composeScope = ComposeScope <$> o .: "configuration" <*> o .: "profiles" <*> o .: "files"
    case kind of
      "dependencies" -> parse 6 (Dependencies <$> component)
      "modules" -> parse 8 (Modules <$> component <*> o .: "inventory" <*> o .: "captures")
      "sequence" -> parse 4 (Sequence <$> o .: "transcript" <*> o .: "run")
      "c4-containers" | KM.size o == 2 -> parse 2 (pure (C4 Containers Nothing))
                      | otherwise -> parse 4 (C4 Containers . Just <$> capture)
      "c4-dynamic" -> parse 5 (C4 <$> (Dynamic <$> o .: "track") <*> (Just <$> capture))
      "c4-components" | KM.size o == 2 -> parse 2 (pure (Components Nothing))
                      | otherwise -> parse 5 (Components . Just <$> ((,,) <$> o .: "capture" <*> o .: "run" <*> o .: "executable"))
      "c4-compose" -> parse 6 (ComposeDeployment <$> o .: "capture" <*> composeScope)
      "c4-context" | KM.size o == 2 -> parse 2 (pure (ComposeContext Nothing))
                   | otherwise -> parse 6 (ComposeContext . Just <$> ((,) <$> o .: "capture" <*> composeScope))
      "c4-kubernetes" -> parse 6 (KubernetesDeployment <$> o .: "capture" <*>
        (KubernetesScope <$> o .: "configuration" <*> o .: "defaultNamespace" <*> o .: "files"))
      "c4-terraform" -> parse 5 (TerraformDeployment <$> o .: "capture" <*>
        (TerraformScope <$> o .: "configuration" <*> o .: "files"))
      "c4-image-joins" -> parse 8 (ImageJoins <$> o .: "capture" <*> o .: "artifacts" <*>
        (KubernetesScope <$> o .: "configuration" <*> o .: "defaultNamespace" <*> o .: "files") <*>
        o .: "buildConfiguration")
      _ -> fail ("Unknown view kind " ++ kind)

inputFiles :: Input -> [FilePath]
inputFiles (Dependencies (ComponentInput plan _ _ _)) = [plan]
inputFiles (Modules (ComponentInput plan _ _ _) inventory captures) = [plan, inventory, captures]
inputFiles (Sequence transcript _) = [transcript]
inputFiles (C4 _ source) = maybe [] (pure . fst) source
inputFiles (Components source) = [file | Just (file,_,_) <- [source]]
inputFiles (ComposeDeployment capture _) = [capture]
inputFiles (ComposeContext source) = maybe [] (pure . fst) source
inputFiles (KubernetesDeployment capture _) = [capture]
inputFiles (TerraformDeployment capture _) = [capture]
inputFiles (ImageJoins capture receipts _ _) = [capture,receipts]

sourceName :: Input -> FilePath
sourceName (Dependencies _) = "dependencies.puml"
sourceName (Modules _ _ _) = "modules.puml"
sourceName (Sequence _ _) = "sequence.puml"
sourceName (C4 view _) = c4Source view ++ ".puml"
sourceName (Components _) = "c4-components.puml"
sourceName (ComposeDeployment _ _) = "c4-compose.puml"
sourceName (ComposeContext _) = "c4-context.puml"
sourceName (KubernetesDeployment _ _) = "c4-kubernetes.puml"
sourceName (TerraformDeployment _ _) = "c4-terraform.puml"
sourceName (ImageJoins _ _ _ _) = "c4-image-joins.puml"

buildViews :: FilePath -> FilePath -> String -> FilePath -> Destination -> String -> [String]
           -> (FilePath -> FilePath -> String -> Input -> FilePath -> IO ()) -> IO ()
buildViews root recipe revision assets destination command args projectView = do
  unless (length revision == 40 && all isHexDigit revision) (die "Expected a full checkout Git revision")
  bytes <- withBinaryFile recipe ReadMode $ \handle -> B.hGet handle (256 * 1024 + 1)
  unless (B.length bytes <= 256 * 1024) (die "Build recipe exceeds 256 KiB")
  Recipe schema views sourceRevision <- either die pure (uniqueJSON bytes >>= parseEither parseJSON)
  let names = [name | View name _ <- views]
      reserved = case destination of
        Versioned _ -> ["index.json","README.md"]
        Fresh _ -> ["index.json"]
      relative path = not (null path) && isRelative path &&
                      all (\part -> part /= "." && part /= "..") (splitDirectories path)
  unless (schema == 1 && maybe True (== revision) sourceRevision &&
          all (\name -> token name && notElem '/' name && notElem name reserved) names &&
          length names == S.size (S.fromList names) &&
          and [all relative (inputFiles input) | View _ input <- views])
    (die "Invalid schema, source pin, view name or capture path in build recipe")
  project <- canonicalizePath root
  assetDir <- canonicalizePath assets
  let generate = stageViews project assetDir
  case destination of
    Versioned mode -> withPublication Repository mode project (generate True sourceRevision bytes views)
    Fresh requested -> do
      let target = dropTrailingPathSeparator requested
      parent <- canonicalizePath (takeDirectory target)
      let output = parent </> takeFileName target
      requireFresh output
      generate False sourceRevision bytes views output
  where
    stageViews project assetDir versioned sourceRevision recipeBytes views output = do
      environment <- getEnvironment
      withTempDirectory (takeDirectory output) ".diagram-build" $ \work -> do
        let captures = work </> "captures"
            bundle = work </> "bundle"
            captureVariable = "PLAN_DIAGRAMS_CAPTURE_DIR"
            buildEnvironment = (captureVariable, captures) : filter ((/= captureVariable) . fst) environment
        createDirectory captures
        status <- withCreateProcess (proc command args) {cwd = Just project, env = Just buildEnvironment} $
          \_ _ _ handle -> waitForProcess handle
        unless (status == ExitSuccess) (exitWith status)
        createDirectory bundle
        entries <- forM (sortOn (\(View name _) -> name) views) $ \(View name input) -> do
          let raw = work </> "view"
              rendered = bundle </> name
              source = sourceName input
              evidence = raw </> "evidence.json"
          projectView project captures revision input raw
          when versioned (removeCheckoutRevision evidence)
          evidenceBytes <- B.readFile evidence
          present <- doesFileExist (raw </> source)
          if present
            then do
              renderSvg assetDir raw rendered
              removePathForcibly raw
            else renameDirectory raw rendered
          renderPin <- if versioned && present && source == "c4-dynamic.puml"
            then do
              renderBytes <- B.readFile (rendered </> "render.json")
              pure ["renderSha256" .= show (sha256 renderBytes)]
            else pure []
          pure (object (["name" .= name, "kind" .= takeBaseName source,
                         "evidence" .= (name </> "evidence.json"),
                         "render" .= if present then Just (name </> "render.json") else Nothing] ++
                        ["evidenceSha256" .= show (sha256 evidenceBytes) | versioned] ++ renderPin))
        let provenance = if versioned
              then ["generatorVersion" .= showVersion Package.version, "recipeSha256" .= show (sha256 recipeBytes),
                    "sourceRevision" .= sourceRevision]
              else ["checkoutRevision" .= revision]
        L.writeFile (bundle </> "index.json") (encode (object
          (["schema" .= (1 :: Int), "views" .= entries] ++ provenance)) <> "\n")
        requireFresh output
        renameDirectory bundle output

removeCheckoutRevision :: FilePath -> IO ()
removeCheckoutRevision path = do
  bytes <- B.readFile path
  case uniqueJSON bytes of
    Right (Object fields) -> L.writeFile path (encode (Object (KM.delete "checkoutRevision" fields)) <> "\n")
    _ -> die "Expected object evidence for versioned publication"

requireFresh :: FilePath -> IO ()
requireFresh path = do
  exists <- doesPathExist path
  symlink <- catchIOError (pathIsSymbolicLink path) $ \err ->
    if isDoesNotExistError err then pure False else ioError err
  when (exists || symlink) (die "Build diagram output directory must be fresh")
