{-# LANGUAGE OverloadedStrings #-}

module C4Project (composeC4) where

import Composition
import Control.Monad (forM, unless)
import Data.Aeson (FromJSON(..), Value, encode, object, withObject, (.:), (.=))
import qualified Data.Aeson.KeyMap as KM
import qualified Data.ByteString as B
import qualified Data.ByteString.Lazy as L
import Data.Char (isHexDigit, toLower)
import Data.List (isPrefixOf, sortOn)
import qualified Data.Set as S
import Requirements (Reference, readReferences, referenceFields, referenceLinks, validateObservedReferences)
import SequenceSyntax (token)
import System.Directory (canonicalizePath, createDirectory, doesPathExist, renameDirectory)
import System.Exit (die)
import System.FilePath ((</>), dropTrailingPathSeparator, takeDirectory)
import System.IO.Temp (withTempDirectory)
import Svg (renderSvg)

data Catalog = Catalog Int [Member] [Scenario]
data Scenario = Scenario Member Member String String
data Runtime = Runtime Int String String String String String String [Value] [Value] [Value] [Reference]

instance FromJSON Catalog where
  parseJSON = withObject "C4 project catalog" $ \o -> do
    unless (KM.size o == 3) (fail "Expected schema, libraries and scenarios")
    Catalog <$> o .: "schema" <*> o .: "libraries" <*> o .: "scenarios"

instance FromJSON Scenario where
  parseJSON = withObject "C4 scenario" $ \o -> do
    unless (KM.size o == 4) (fail "Expected build, runtime, run and track")
    Scenario <$> o .: "build" <*> o .: "runtime" <*> o .: "run" <*> o .: "track"

instance FromJSON Runtime where
  parseJSON = withObject "published C4 runtime evidence" $ \o ->
    Runtime <$> o .: "schema" <*> o .: "kind" <*> o .: "scope" <*> o .: "run" <*> o .: "track"
      <*> o .: "outcome" <*> (map toLower <$> o .: "buildEvidenceSha256")
      <*> o .: "containers" <*> o .: "relationships" <*> o .: "omissions" <*> readReferences o

composeC4 :: FilePath -> FilePath -> FilePath -> FilePath -> IO ()
composeC4 catalog artifacts assets destination = do
  Catalog schema libraries scenarios <- readInput (256 * 1024) catalog >>= decode
  let names = [name app | Scenario app _ _ _ <- scenarios]
      validScenario (Scenario build runtime run track) =
        validMember build && validMember runtime && token run && token track &&
        repository build == repository runtime && sourceRevision build == sourceRevision runtime
      unique labels = S.size (S.fromList labels) == length labels
  ensure (schema == 1 && not (null scenarios) && length scenarios <= 16 && length libraries <= 32 &&
          all validScenario scenarios && all validMember libraries && unique names && unique (map name libraries))
    "Invalid pinned C4 project catalog"
  libraryViews <- traverse (observe artifacts) (sortOn name libraries)
  ensure (all (\(Observation _ _ root _ _) -> isLibrary root) libraryViews) "Expected library component publications"
  let output = dropTrailingPathSeparator destination
  parent <- canonicalizePath (takeDirectory output)
  exists <- doesPathExist output
  ensure (not exists) "Project C4 output directory must be fresh"
  withTempDirectory parent ".c4-composition" $ \work -> do
    let project = work </> "project"
        runs = project </> "scenarios"
    createDirectory project
    createDirectory runs
    rows <- forM (sortOn (\(Scenario build _ _ _) -> name build) scenarios) $
      composeScenario artifacts assets libraryViews runs
    L.writeFile (project </> "evidence.json") (encode (object
      ["schema" .= (1 :: Int), "kind" .= ("c4-project" :: String), "scope" .= ("separate-test-runs" :: String),
       "scenarios" .= map fst rows]) <> "\n")
    writeFile (project </> "index.md") (unlines (["# Project C4 scenarios", "", "[Pinned evidence index](evidence.json)", ""] ++ concatMap snd rows))
    renameDirectory project output

composeScenario :: FilePath -> FilePath -> [Observation] -> FilePath -> Scenario -> IO (Value, [String])
composeScenario artifacts assets libraries runs (Scenario app runtime run track) = do
  build@(PinnedView _ _ buildHash _ _ buildProvenance) <- readPinnedView "dependencies" artifacts app
  Observation _ _ root nodes _ <- observePinned app build
  ensure (isExecutable root) ("Expected an executable build for " ++ name app)
  PinnedView source evidence _ renderPath renderPin provenance <- readPinnedView "c4-dynamic" artifacts runtime
  Runtime schema kind scope observedRun observedTrack outcome observedBuild containers relationships omissions refs <- decode evidence
  ensure (schema == 1 && kind == "c4-dynamic" && scope == "test-run" && observedRun == run &&
          observedTrack == track && observedBuild == buildHash) ("C4 run, track or build pin mismatch for " ++ name app)
  either die pure (validateObservedReferences relationships refs)
  let target = runs </> name app
      relative = "scenarios" </> name app
  rendered <- case (renderPath,renderPin) of
    (Nothing,Nothing) | elem outcome ["passed","skipped"] && null containers && null relationships && not (null omissions) -> do
      createDirectory target
      B.writeFile (target </> "evidence.json") evidence
      pure False
    (Just path, Just pin) | path == view runtime </> "render.json" && length pin == 64 && all isHexDigit pin &&
                           outcome == "passed" && not (null containers || null relationships) -> do
      uml <- readInput (1024 * 1024) (source </> "c4-dynamic.puml")
      withTempDirectory runs ".view" $ \raw -> do
        B.writeFile (raw </> "evidence.json") evidence
        B.writeFile (raw </> "c4-dynamic.puml") uml
        renderSvg assets raw target
      manifest <- readInput (256 * 1024) (target </> "render.json")
      ensure (digest manifest == pin) ("C4 render pin mismatch for " ++ name app)
      pure True
    _ -> die ("Expected a pinned C4 render or recorded omission for " ++ name app)
  let selected = S.toAscList (S.fromList [key | (key,_) <- nodes, isLibrary key,
                  any (\(Observation _ _ lib _ _) -> family key == family lib) libraries])
      links = [(key,[lib | lib@(Observation _ _ ident _ _) <- libraries, key == ident]) | key <- selected]
      matches = [(member, pin) | (_, [Observation member pin _ _ _]) <- links]
      unavailable = [object ["identity" .= key, "reason" .=
                       (if null candidates then "no-matching-library-publication" else "ambiguous-library-publication" :: String)] |
                       (key,candidates) <- links, length candidates /= 1]
      index = object (["name" .= name app, "build" .= buildProvenance, "runtime" .= provenance, "root" .= root,
        "run" .= run, "track" .= track, "libraries" .= map snd matches, "libraryOmissions" .= unavailable,
        "evidence" .= (relative </> "evidence.json"), "renderSha256" .= renderPin, "diagram" .=
          if rendered then Just (relative </> "c4-dynamic.svg") else Nothing] ++ referenceFields refs)
      summary = ["## " ++ name app, "",
        "[Run evidence](" ++ relative </> "evidence.json" ++ ") · [Executable build](" ++
          detailUrl (repository app) (publicationRevision app) (view app) ++ ")"] ++
        ["[Observed dynamic view](" ++ relative </> "c4-dynamic.svg" ++ ")" | rendered] ++
        ["- [" ++ name member ++ "](" ++ detailUrl (repository member) (publicationRevision member) (view member) ++ ")"
          | (member,_) <- matches] ++
        ["- Requirement reference [" ++ ident ++ "](" ++ url ++ ")" | (ident,url) <- referenceLinks refs] ++ [""]
  pure (index,summary)

componentOf :: Key -> String
componentOf (Key _ _ component _ _ _ _) = maybe "" id component

isLibrary :: Key -> Bool
isLibrary key = componentOf key == "lib" || "lib:" `isPrefixOf` componentOf key

isExecutable :: Key -> Bool
isExecutable key = "exe:" `isPrefixOf` componentOf key

family :: Key -> (String, Maybe String)
family (Key package _ component _ _ _ _) = (package,component)
