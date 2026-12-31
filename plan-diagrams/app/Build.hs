{-# LANGUAGE OverloadedStrings #-}

module Build (Input(..), ComponentInput(..), buildViews) where

import Control.Monad (forM, unless, when)
import Data.Aeson (FromJSON(..), encode, object, withObject, (.:), (.=))
import qualified Data.Aeson.KeyMap as KM
import Data.Aeson.Types (Parser, parseEither)
import qualified Data.ByteString as B
import qualified Data.ByteString.Lazy as L
import Data.Char (isHexDigit)
import Data.List (sortOn)
import qualified Data.Set as S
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
import Verification.Cabal.JSON (uniqueJSON)

data Recipe = Recipe Int [View]
data View = View String Input
data Input
  = Dependencies ComponentInput
  | Modules ComponentInput FilePath FilePath
  | Sequence FilePath String
data ComponentInput = ComponentInput FilePath String String String

instance FromJSON Recipe where
  parseJSON = withObject "diagram build recipe" $ \o -> do
    unless (KM.size o == 2) (fail "Expected schema and views")
    Recipe <$> o .: "schema" <*> o .: "views"

instance FromJSON View where
  parseJSON = withObject "diagram build view" $ \o -> do
    name <- o .: "name"
    kind <- o .: "kind" :: Parser String
    let parse count input = do
          unless (KM.size o == count) (fail "Unexpected view fields")
          View name <$> input
        component = ComponentInput <$> o .: "plan" <*> o .: "package" <*> o .: "component" <*> o .: "configuration"
    case kind of
      "dependencies" -> parse 6 (Dependencies <$> component)
      "modules" -> parse 8 (Modules <$> component <*> o .: "inventory" <*> o .: "captures")
      "sequence" -> parse 4 (Sequence <$> o .: "transcript" <*> o .: "run")
      _ -> fail ("Unknown view kind " ++ kind)

inputFiles :: Input -> [FilePath]
inputFiles (Dependencies (ComponentInput plan _ _ _)) = [plan]
inputFiles (Modules (ComponentInput plan _ _ _) inventory captures) = [plan, inventory, captures]
inputFiles (Sequence transcript _) = [transcript]

sourceName :: Input -> FilePath
sourceName (Dependencies _) = "dependencies.puml"
sourceName (Modules _ _ _) = "modules.puml"
sourceName (Sequence _ _) = "sequence.puml"

buildViews :: FilePath -> FilePath -> String -> FilePath -> FilePath -> String -> [String]
           -> (FilePath -> FilePath -> String -> Input -> FilePath -> IO ()) -> IO ()
buildViews root recipe revision assets destination command args projectView = do
  unless (length revision == 40 && all isHexDigit revision) (die "Expected a full checkout Git revision")
  bytes <- withBinaryFile recipe ReadMode $ \handle -> B.hGet handle (256 * 1024 + 1)
  unless (B.length bytes <= 256 * 1024) (die "Build recipe exceeds 256 KiB")
  Recipe schema views <- either die pure (uniqueJSON bytes >>= parseEither parseJSON)
  let names = [name | View name _ <- views]
      relative path = not (null path) && isRelative path &&
                      all (\part -> part /= "." && part /= "..") (splitDirectories path)
  unless (schema == 1 && all (\name -> token name && notElem '/' name && name /= "index.json") names &&
          length names == S.size (S.fromList names) &&
          and [all relative (inputFiles input) | View _ input <- views])
    (die "Invalid schema, view name or capture path in build recipe")
  project <- canonicalizePath root
  assetDir <- canonicalizePath assets
  let target = dropTrailingPathSeparator destination
  parent <- canonicalizePath (takeDirectory target)
  let output = parent </> takeFileName target
  requireFresh output
  environment <- getEnvironment
  withTempDirectory parent ".diagram-build" $ \work -> do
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
      projectView project captures revision input raw
      present <- doesFileExist (raw </> source)
      if present
        then do
          renderSvg assetDir raw rendered
          removePathForcibly raw
        else renameDirectory raw rendered
      pure (object ["name" .= name, "kind" .= takeBaseName source,
                    "evidence" .= (name </> "evidence.json"),
                    "render" .= if present then Just (name </> "render.json") else Nothing])
    L.writeFile (bundle </> "index.json") (encode (object
      ["schema" .= (1 :: Int), "checkoutRevision" .= revision, "views" .= entries]) <> "\n")
    requireFresh output
    renameDirectory bundle output

requireFresh :: FilePath -> IO ()
requireFresh path = do
  exists <- doesPathExist path
  symlink <- catchIOError (pathIsSymbolicLink path) $ \err ->
    if isDoesNotExistError err then pure False else ioError err
  when (exists || symlink) (die "Build diagram output directory must be fresh")
