{-# LANGUAGE OverloadedStrings #-}

module Pages (pages) where

import Composition (detailUrl, segment, validRepository)
import Control.Monad (forM, unless)
import Data.Aeson (FromJSON(..), Value, encode, object, withObject, (.:), (.=))
import Data.Aeson.Types (Parser, parseEither)
import qualified Data.ByteString as B
import qualified Data.ByteString.Lazy as L
import Data.Char (isHexDigit, toLower)
import qualified Data.Map.Strict as M
import qualified Data.Set as S
import Requirements (Reference, readReferences, referenceLinks, requirementRepository, validateObservedReferences)
import SequenceSyntax (token)
import System.Directory (canonicalizePath, createDirectory, doesPathExist, removeFile, renameDirectory)
import System.Exit (die)
import System.FilePath ((</>), dropTrailingPathSeparator, takeDirectory)
import System.IO (IOMode(ReadMode), withBinaryFile)
import System.IO.Temp (withTempDirectory)
import System.Posix.Files (getSymbolicLinkStatus, isDirectory, isRegularFile)
import Svg (renderSvg)
import Verification.Cabal.JSON (uniqueJSON)
import Verification.Cabal.Plan (sha256)

data Destination = Destination Int String String String Bool (M.Map String Bool)
data Overview = Overview Int String [Root]
data Root = Root String String String String
data C4Index = C4Index Int String String [Scenario]
data Scenario = Scenario
  String String String Root Root [Root] String String (Maybe String) (Maybe String) [Reference]
data RunEvidence = RunEvidence Int String String String String String [Value] [Value] [Value] [Reference]

instance FromJSON Destination where
  parseJSON = withObject "Pages destination receipt" $ \o ->
    Destination <$> o .: "schema" <*> o .: "repository" <*> o .: "revision" <*> o .: "repositoryVisibility"
      <*> o .: "sitePublic" <*> o .: "publicMembers"

instance FromJSON Overview where
  parseJSON = withObject "project overview" $ \o -> Overview <$> o .: "schema" <*> o .: "kind" <*> o .: "roots"

instance FromJSON Root where
  parseJSON = withObject "project root" $ \o -> o .: "input" >>= pinnedRoot

pinnedRoot :: Value -> Parser Root
pinnedRoot = withObject "pinned Pages target" $ \o ->
  Root <$> o .: "name" <*> o .: "repository" <*> o .: "publicationRevision" <*> o .: "view"

instance FromJSON C4Index where
  parseJSON = withObject "C4 project index" $ \o ->
    C4Index <$> o .: "schema" <*> o .: "kind" <*> o .: "scope" <*> o .: "scenarios"

instance FromJSON Scenario where
  parseJSON = withObject "C4 Pages scenario" $ \o -> do
    app <- o .: "build" >>= pinnedRoot
    runtime <- o .: "runtime"
    observed <- pinnedRoot runtime
    hash <- withObject "C4 runtime pin" (.: "evidenceSha256") runtime
    libraries <- o .: "libraries" >>= traverse pinnedRoot
    Scenario <$> o .: "name" <*> o .: "run" <*> o .: "track" <*> pure app <*> pure observed
      <*> pure libraries <*> pure hash <*> o .: "evidence" <*> o .: "diagram" <*> o .: "renderSha256" <*> readReferences o

instance FromJSON RunEvidence where
  parseJSON = withObject "C4 run evidence" $ \o ->
    RunEvidence <$> o .: "schema" <*> o .: "kind" <*> o .: "scope" <*> o .: "run" <*> o .: "track"
      <*> o .: "outcome" <*> o .: "containers" <*> o .: "relationships" <*> o .: "omissions" <*> readReferences o

ensure :: Bool -> String -> IO ()
ensure ok message = unless ok (die message)

readFileBounded :: Int -> FilePath -> IO B.ByteString
readFileBounded limit path = do
  status <- getSymbolicLinkStatus path
  ensure (isRegularFile status) ("Expected a regular Pages input at " ++ path)
  withBinaryFile path ReadMode $ \handle -> do
    bytes <- B.hGet handle (limit + 1)
    ensure (B.length bytes <= limit) ("Pages input exceeds size limit at " ++ path)
    pure bytes

decode :: FromJSON a => B.ByteString -> IO a
decode = either die pure . (>>= parseEither parseJSON) . uniqueJSON

validRevision :: String -> Bool
validRevision revision = length revision == 40 && all isHexDigit revision

small, large :: Int
small = 1024 * 1024
large = 8 * small

hashBytes :: B.ByteString -> String
hashBytes = show . sha256

checkDirectory :: FilePath -> IO ()
checkDirectory path = do
  status <- getSymbolicLinkStatus path
  ensure (isDirectory status) "Expected a project bundle directory"

validRoot :: Root -> Bool
validRoot (Root label repo pin view) = all segment [label,view] && validRepository repo && validRevision pin

rootRepository :: Root -> String
rootRepository (Root _ repo _ _) = repo

pages :: FilePath -> Maybe FilePath -> FilePath -> FilePath -> FilePath -> IO ()
pages bundle c4 receipt assets destination = do
  Destination schema repository revision visibility sitePublic members <- readFileBounded small receipt >>= decode
  ensure (schema == 1 && validRepository repository && validRevision revision) "Invalid Pages destination receipt"
  ensure ((visibility == "public" && sitePublic) || (visibility == "private" && not sitePublic))
    "Pages visibility does not match the project repository"
  checkDirectory bundle
  evidence <- readFileBounded large (bundle </> "evidence.json")
  Overview version kind roots <- decode evidence
  ensure (version == 1 && kind == "project-overview" && not (null roots) && length roots <= 32)
    "Expected a bounded composed project overview"
  let visible repo = (map toLower repo == map toLower repository) || M.lookup repo members == Just True
  ensure (all validRoot roots) "Invalid Pages target detail"
  ensure (all (visible . rootRepository) roots) "A member publication is outside the Pages audience"
  c4Input <- traverse (readC4Index visible) c4
  source <- readFileBounded small (bundle </> "dependencies.puml")
  svg <- readFileBounded large (bundle </> "dependencies.svg")
  render <- readFileBounded small (bundle </> "render.json")
  let output = dropTrailingPathSeparator destination
  parent <- canonicalizePath (takeDirectory output)
  exists <- doesPathExist output
  ensure (not exists) "Pages output directory must be fresh"
  withTempDirectory parent ".diagram-pages" $ \work -> do
    let raw = work </> "source"
        site = work </> "site"
    createDirectory raw
    B.writeFile (raw </> "evidence.json") evidence
    B.writeFile (raw </> "dependencies.puml") source
    renderSvg assets raw site
    actualSvg <- readFileBounded large (site </> "dependencies.svg")
    actualRender <- readFileBounded small (site </> "render.json")
    ensure (actualSvg == svg && actualRender == render) "Pages bundle differs from its pinned offline render"
    removeFile (site </> "dependencies.puml")
    c4Publication <- traverse (publishC4Site assets site repository) c4Input
    writeFile (site </> "index.html") (html repository roots (maybe False (const True) c4Input))
    L.writeFile (site </> "publication.json") (encode (object (
      ["schema" .= (1 :: Int), "repository" .= repository, "revision" .= revision,
       "evidenceSha256" .= hashBytes evidence, "svgSha256" .= hashBytes svg] ++
      ["c4" .= manifest | Just manifest <- [c4Publication]])) <> "\n")
    renameDirectory site output

html :: String -> [Root] -> Bool -> String
html repository roots hasC4 = unlines
  (["<!doctype html>", "<html lang=\"en\"><head><meta charset=\"utf-8\">",
    "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">",
    "<title>" ++ repository ++ " dependencies</title></head><body>",
    "<main><h1>" ++ repository ++ " dependencies</h1>",
    "<p><img src=\"dependencies.svg\" alt=\"Project dependency relationships\"></p>",
    "<p><a href=\"evidence.json\">Evidence index</a> · <a href=\"publication.json\">Publication manifest</a></p>"] ++
    ["<p><a href=\"c4/\">C4 scenarios</a></p>" | hasC4] ++
    ["<h2>Pinned target views</h2><ul>"] ++ map rootLink roots ++ ["</ul></main></body></html>"])

rootLink :: Root -> String
rootLink (Root label repo pin view) = "<li><a href=\"" ++ detailUrl repo pin view ++ "\">" ++ label ++ "</a></li>"

readC4Index :: (String -> Bool) -> FilePath -> IO (FilePath, B.ByteString, [Scenario])
readC4Index visible bundle = do
  checkDirectory bundle
  checkDirectory (bundle </> "scenarios")
  evidence <- readFileBounded large (bundle </> "evidence.json")
  C4Index schema kind scope scenarios <- decode evidence
  let labels = [label | Scenario label _ _ _ _ _ _ _ _ _ _ <- scenarios]
      members = concat [build:runtime:libraries | Scenario _ _ _ build runtime libraries _ _ _ _ _ <- scenarios]
      sources = [requirementRepository ref | Scenario _ _ _ _ _ _ _ _ _ _ refs <- scenarios, ref <- refs]
      validScenario (Scenario label run track _ _ libraries hash path diagram render _) =
        segment label && token run && token track && length libraries <= 32 &&
        fullDigest hash && path == ("scenarios" </> label </> "evidence.json") &&
        case (diagram,render) of
          (Nothing,Nothing) -> True
          (Just svg,Just pin) -> svg == ("scenarios" </> label </> "c4-dynamic.svg") && fullDigest pin
          _ -> False
  ensure (schema == 1 && kind == "c4-project" && scope == "separate-test-runs" &&
          not (null scenarios) && length scenarios <= 16 && length labels == S.size (S.fromList labels) &&
          all validScenario scenarios && all validRoot members) "Invalid C4 Pages index"
  ensure (all (visible . rootRepository) members) "A C4 member publication is outside the Pages audience"
  ensure (all visible sources) "A C4 requirement source is outside the Pages audience"
  pure (bundle,evidence,scenarios)
  where
    fullDigest value = length value == 64 && all isHexDigit value

publishC4Site :: FilePath -> FilePath -> String -> (FilePath, B.ByteString, [Scenario]) -> IO Value
publishC4Site assets site repository (bundle,evidence,scenarios) = do
  let root = site </> "c4"
  createDirectory root
  createDirectory (root </> "scenarios")
  B.writeFile (root </> "evidence.json") evidence
  rows <- forM scenarios $ \scenario@(Scenario label _ _ _ _ _ hash _ _ _ _) -> do
    svg <- publishScenario assets bundle root scenario
    pure (object ["name" .= label, "evidenceSha256" .= hash, "svgSha256" .= svg])
  writeFile (root </> "index.html") (unlines
    (["<!doctype html>", "<html lang=\"en\"><head><meta charset=\"utf-8\">",
      "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">",
      "<title>" ++ repository ++ " C4 scenarios</title></head><body>",
      "<main><h1>C4 scenarios</h1>",
      "<p><a href=\"../\">Dependency overview</a> · <a href=\"evidence.json\">C4 evidence index</a> · <a href=\"../publication.json\">Publication manifest</a></p>"] ++
      concatMap scenarioHtml scenarios ++ ["</main></body></html>"]))
  pure (object ["evidenceSha256" .= hashBytes evidence, "scenarios" .= rows])

publishScenario :: FilePath -> FilePath -> FilePath -> Scenario -> IO (Maybe String)
publishScenario assets bundle root (Scenario label run track _ _ _ hash relative diagram render indexedRefs) = do
  let input = bundle </> "scenarios" </> label
      target = root </> "scenarios" </> label
  checkDirectory input
  evidence <- readFileBounded large (bundle </> relative)
  ensure (hashBytes evidence == hash) ("C4 Pages evidence digest mismatch for " ++ label)
  RunEvidence schema kind scope observedRun observedTrack outcome containers relationships omissions refs <- decode evidence
  ensure (schema == 1 && kind == "c4-dynamic" && scope == "test-run" && observedRun == run && observedTrack == track)
    ("C4 Pages run or track mismatch for " ++ label)
  ensure (refs == indexedRefs) ("C4 Pages requirement references differ from the run evidence for " ++ label)
  either die pure (validateObservedReferences relationships refs)
  case (diagram,render) of
    (Just _,Just pin) | outcome == "passed" && not (null containers || null relationships) -> do
      source <- readFileBounded small (input </> "c4-dynamic.puml")
      expectedSvg <- readFileBounded large (input </> "c4-dynamic.svg")
      withTempDirectory root ".c4-pages" $ \raw -> do
        B.writeFile (raw </> "evidence.json") evidence
        B.writeFile (raw </> "c4-dynamic.puml") source
        renderSvg assets raw target
      actualSvg <- readFileBounded large (target </> "c4-dynamic.svg")
      manifest <- readFileBounded small (target </> "render.json")
      ensure (actualSvg == expectedSvg && hashBytes manifest == pin) ("C4 Pages render pin mismatch for " ++ label)
      removeFile (target </> "c4-dynamic.puml")
      pure (Just (hashBytes actualSvg))
    (Nothing,Nothing) | elem outcome ["passed","skipped"] && null containers && null relationships && not (null omissions) -> do
      createDirectory target
      B.writeFile (target </> "evidence.json") evidence
      pure Nothing
    _ -> die ("Expected a C4 Pages render or recorded omission for " ++ label)

scenarioHtml :: Scenario -> [String]
scenarioHtml (Scenario label _ _ build _ libraries _ evidence diagram _ refs) =
  ["<section><h2>" ++ label ++ "</h2><p><a href=\"" ++ evidence ++ "\">Run evidence</a></p>"] ++
  case diagram of
    Just path -> ["<p><img src=\"" ++ path ++ "\" alt=\"Observed messages for " ++ label ++ "\"></p>"] ++ links
    Nothing -> ["<p>This run has omission evidence.</p>"] ++ links
  where
    links = ["<ul>"] ++ map rootLink (build:libraries) ++
      ["<li>Requirement reference <a href=\"" ++ url ++ "\">" ++ ident ++ "</a></li>" | (ident,url) <- referenceLinks refs] ++
      ["</ul></section>"]
