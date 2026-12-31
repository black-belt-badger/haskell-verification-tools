{-# LANGUAGE OverloadedStrings #-}

module Pages (pages) where

import Composition (detailUrl, segment, validRepository)
import Control.Monad (unless)
import Data.Aeson (FromJSON(..), encode, object, withObject, (.:), (.=))
import Data.Aeson.Types (parseEither)
import qualified Data.ByteString as B
import qualified Data.ByteString.Lazy as L
import Data.Char (isHexDigit, toLower)
import qualified Data.Map.Strict as M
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

instance FromJSON Destination where
  parseJSON = withObject "Pages destination receipt" $ \o ->
    Destination <$> o .: "schema" <*> o .: "repository" <*> o .: "revision" <*> o .: "repositoryVisibility"
      <*> o .: "sitePublic" <*> o .: "publicMembers"

instance FromJSON Overview where
  parseJSON = withObject "project overview" $ \o -> Overview <$> o .: "schema" <*> o .: "kind" <*> o .: "roots"

instance FromJSON Root where
  parseJSON = withObject "project root" $ \o -> do
    member <- o .: "input"
    Root <$> member .: "name" <*> member .: "repository" <*> member .: "publicationRevision" <*> member .: "view"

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

pages :: FilePath -> FilePath -> FilePath -> FilePath -> IO ()
pages bundle receipt assets destination = do
  Destination schema repository revision visibility sitePublic members <- readFileBounded small receipt >>= decode
  ensure (schema == 1 && validRepository repository && validRevision revision) "Invalid Pages destination receipt"
  ensure ((visibility == "public" && sitePublic) || (visibility == "private" && not sitePublic))
    "Pages visibility does not match the project repository"
  status <- getSymbolicLinkStatus bundle
  ensure (isDirectory status) "Expected a project bundle directory"
  evidence <- readFileBounded large (bundle </> "evidence.json")
  Overview version kind roots <- decode evidence
  ensure (version == 1 && kind == "project-overview" && not (null roots) && length roots <= 32)
    "Expected a bounded composed project overview"
  let valid (Root label repo pin view) = all segment [label,view] && validRepository repo && validRevision pin
      visible (Root _ repo _ _) = (map toLower repo == map toLower repository) || M.lookup repo members == Just True
  ensure (all valid roots) "Invalid Pages target detail"
  ensure (all visible roots) "A member publication is outside the Pages audience"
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
    writeFile (site </> "index.html") (html repository roots)
    L.writeFile (site </> "publication.json") (encode (object
      ["schema" .= (1 :: Int), "repository" .= repository, "revision" .= revision,
       "evidenceSha256" .= show (sha256 evidence), "svgSha256" .= show (sha256 svg)]) <> "\n")
    renameDirectory site output
  where
    small = 1024 * 1024
    large = 8 * small

html :: String -> [Root] -> String
html repository roots = unlines
  (["<!doctype html>", "<html lang=\"en\"><head><meta charset=\"utf-8\">",
    "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">",
    "<title>" ++ repository ++ " dependencies</title></head><body>",
    "<main><h1>" ++ repository ++ " dependencies</h1>",
    "<p><img src=\"dependencies.svg\" alt=\"Project dependency relationships\"></p>",
    "<p><a href=\"evidence.json\">Evidence index</a> · <a href=\"publication.json\">Publication manifest</a></p>",
    "<h2>Pinned target views</h2><ul>"] ++ map item roots ++ ["</ul></main></body></html>"])
  where
    item (Root label repo pin view) = "<li><a href=\"" ++ detailUrl repo pin view ++ "\">" ++ label ++ "</a></li>"
