{-# LANGUAGE OverloadedStrings #-}

module Svg (renderSvg) where

import C4 (c4Input)
import Control.Exception (bracketOnError)
import Control.Monad (unless)
import Data.Aeson (Value, eitherDecodeStrict', encode, object, (.=))
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as C
import qualified Data.ByteString.Lazy as L
import Data.Char (isAscii, isAlphaNum, isDigit)
import Data.List (isInfixOf, stripPrefix)
import qualified Data.Set as S
import SequenceSyntax (sequenceInput)
import System.Directory (canonicalizePath, createDirectory, doesFileExist, findExecutable, makeAbsolute, removePathForcibly)
import System.Exit (ExitCode(..))
import System.FilePath ((</>))
import System.IO (IOMode(ReadMode, WriteMode), withBinaryFile)
import System.IO.Temp (withSystemTempDirectory)
import System.Process (CreateProcess(..), StdStream(NoStream, UseHandle), proc, waitForProcess, withCreateProcess)
import System.Timeout (timeout)
import qualified Text.XML as XML
import Verification.Cabal.Plan (sha256)

rendererDigest :: String
rendererDigest = "1e7964277a6c3907c640af5d584364d42a2ec86aae7d608ea52d2f45fb281c13"

fonts :: [(FilePath, String)]
fonts =
  [ ("DejaVuSans.ttf", "7da195a74c55bef988d0d48f9508bd5d849425c1770dba5d7bfc6ce9ed848954")
  , ("DejaVuSans-Bold.ttf", "e6476c1b80502924294eed40894c5b18e06c181444ca953e5334262df9c27724")
  , ("DejaVuSans-Oblique.ttf", "4af75fa16ee6d3ad43e1ecec41862c24954af26a55c6bb1ebb27bd486a50f5f4")
  , ("DejaVuSans-BoldOblique.ttf", "eb436dca0c2594b73d8b603b892e374fdfd8d885d25ffb4f18df4c4c0b49e50f")
  ]

mib :: Int
mib = 1024 * 1024

ensure :: Bool -> String -> IO ()
ensure ok message = unless ok (fail message)

readBounded :: Int -> FilePath -> IO B.ByteString
readBounded limit path = withBinaryFile path ReadMode $ \handle -> do
  bytes <- B.hGet handle (limit + 1)
  ensure (B.length bytes <= limit) ("Renderer input or output exceeds size limit: " ++ path)
  pure bytes

copyPinned :: Int -> FilePath -> FilePath -> String -> IO ()
copyPinned limit from to expected = do
  bytes <- readBounded limit from
  ensure (show (sha256 bytes) == expected) ("Renderer asset SHA-256 mismatch: " ++ from)
  B.writeFile to bytes

-- Read only the grammar emitted by the diagram generators. The
-- caller's source cannot add directives or change the renderer profile.
restricted :: String -> B.ByteString -> Maybe B.ByteString
restricted prefix source = case lines (C.unpack source) of
  "@startuml":title:rest | validTitle title, "@enduml":body <- reverse rest -> do
    let (nodes, edges) = span (starts "component ") (reverse body)
    names <- traverse nodeAlias nodes
    let aliases = S.fromList names
    ensureMaybe (S.size aliases == length names && all (validEdge aliases) edges)
    pure (C.pack (unlines (["@startuml", "!pragma layout smetana", "skinparam defaultFontName DejaVu Sans",
                             title] ++ nodes ++ edges ++ ["@enduml"])))
  _ -> Nothing
  where
    starts key = maybe False (const True) . stripPrefix key
    ensureMaybe ok = if ok then Just () else Nothing
    asciiToken c = isAscii c && (isAlphaNum c || c `elem` ("-_.+" :: String))
    validTitle title = case words title of
      ["title", label, "/", compiler] -> title == "title " ++ label ++ " / " ++ compiler
                                         && all asciiToken (label ++ compiler)
      _ -> False
    validAlias alias = case stripPrefix prefix alias of
      Just (first:rest) -> first `elem` ['1'..'9'] && all isDigit rest
      _ -> False
    validLabel label = case break (== '\\') label of
      (first, '\\':'n':second) -> all safeLabel (first ++ second) && not (null first || null second)
                                  && not ("[[" `isInfixOf` label)
      _ -> False
    safeLabel c = asciiToken c || c `elem` (" :'[]" :: String)
    nodeAlias line = do
      payload <- stripPrefix "component \"" line
      let (label, suffix) = break (== '"') payload
      entry <- stripPrefix "\" as " suffix
      let (alias, stereotype) = break (== ' ') entry
          allowed = ["", if prefix == "n" then " <<selected>>" else " <<external>>"]
      ensureMaybe (validLabel label && validAlias alias && stereotype `elem` allowed)
      pure alias
    validEdge aliases line = case words line of
      [from, "-->", to] -> prefix == "m" && line == arrow from to && both from to
      [from, "-->", to, ":", kind] ->
        prefix == "n" && kind `elem` ["depends","exe-depends"] &&
        line == arrow from to ++ " : " ++ kind && both from to
      _ -> False
      where
        both from to = S.member from aliases && S.member to aliases
        arrow from to = from ++ " --> " ++ to

xmlText :: String -> String
xmlText = concatMap (\c -> case c of
  '&' -> "&amp;"
  '<' -> "&lt;"
  '>' -> "&gt;"
  _ -> [c])

renderSvg :: FilePath -> FilePath -> FilePath -> IO ()
renderSvg assets view destination = do
  let choices = [("dependencies", "n"), ("modules", "m"), ("sequence", "p"),
                 ("c4-containers", "c4"), ("c4-dynamic", "c4"), ("c4-compose", "c4"), ("c4-kubernetes", "c4"),
                 ("c4-terraform", "c4"), ("c4-image-joins", "c4"), ("c4-context", "c4"), ("c4-components", "c4")]
  found <- traverse (\(name,prefix) -> do
    present <- doesFileExist (view </> name ++ ".puml")
    pure [(name,prefix) | present]) choices
  (name, prefix) <- case concat found of
    [choice] -> pure choice
    _ -> fail "Expected exactly one generated PlantUML view"
  original <- readBounded mib (view </> name ++ ".puml")
  evidence <- readBounded (8 * mib) (view </> "evidence.json")
  _ <- either (fail . ("Invalid view evidence: " ++)) pure (eitherDecodeStrict' evidence :: Either String Value)
  let prepare = case prefix of
        "p" -> sequenceInput
        "c4" -> c4Input name
        _ -> restricted prefix
  input <- maybe (fail "Unsupported PlantUML input outside the generated diagram format") pure (prepare original)
  java <- findExecutable "java" >>= maybe (fail "Java 21 is required to render SVG") makeAbsolute
  withSystemTempDirectory "plan-svg" $ \temporary -> do
    work <- canonicalizePath temporary
    let jar = "plantuml.jar"
        config = work </> "fonts.conf"
    createDirectory (work </> "fonts")
    copyPinned (32 * mib) (assets </> jar) (work </> jar) rendererDigest
    mapM_ (\(file,digest) -> copyPinned (2 * mib) (assets </> "fonts" </> file) (work </> "fonts" </> file) digest) fonts
    writeFile config ("<fontconfig><dir>" ++ xmlText (work </> "fonts") ++ "</dir><cachedir>" ++
                      xmlText (work </> "font-cache") ++ "</cachedir></fontconfig>\n")
    B.writeFile (work </> "input.puml") input
    svg <- runRenderer java work config
    let digest bytes = show (sha256 bytes)
        manifest = object
          [ "schema" .= (1 :: Int), "plantuml" .= ("1.2025.4" :: String), "plantumlSha256" .= rendererDigest
          , "layout" .= (if prefix == "p" then "sequence" else "smetana" :: String)
          , "style" .= ("plan-diagrams-svg-v1" :: String)
          , "fontRelease" .= ("DejaVu 2.37" :: String), "fonts" .= map (\(file, hash) -> object ["file" .= file,"sha256" .= hash]) fonts
          , "plantumlSourceSha256" .= digest original, "rendererInputSha256" .= digest input
          , "evidenceSha256" .= digest evidence, "svgSha256" .= digest svg ]
    bracketOnError (createDirectory destination) (const (removePathForcibly destination)) $ \_ -> do
      B.writeFile (destination </> name ++ ".puml") original
      B.writeFile (destination </> "evidence.json") evidence
      B.writeFile (destination </> name ++ ".svg") svg
      L.writeFile (destination </> "render.json") (encode manifest <> "\n")

runRenderer :: FilePath -> FilePath -> FilePath -> IO B.ByteString
runRenderer java work config = do
  let output = work </> "output.svg"
      logFile = work </> "renderer.log"
      environment = [("FONTCONFIG_FILE", config), ("FONTCONFIG_PATH", work), ("GRAPHVIZ_DOT", "/dev/null"),
                     ("LC_ALL", "C.UTF-8"), ("TZ", "UTC")]
      jvm = ["-Djava.awt.headless=true", "-Dfile.encoding=UTF-8", "-Duser.language=en", "-Duser.country=US",
             "-Duser.timezone=UTC", "-Duser.home=" ++ work, "-Djava.io.tmpdir=" ++ work]
      bounded spec = withCreateProcess spec {cwd = Just work, env = Just environment} $
        \_ _ _ child -> timeout 20000000 (waitForProcess child)
  stage <- withBinaryFile logFile WriteMode $ \logHandle -> do
    version <- bounded (proc java ["-version"])
      {std_in = NoStream, std_out = UseHandle logHandle, std_err = UseHandle logHandle}
    pure version
  version <- readBounded mib logFile
  ensure (stage == Just ExitSuccess && any (`C.isInfixOf` version) ["version \"21.", "version \"21\""])
    "SVG rendering requires Java 21"
  result <- withBinaryFile (work </> "input.puml") ReadMode $ \input ->
    withBinaryFile output WriteMode $ \svg -> withBinaryFile logFile WriteMode $ \logHandle ->
      bounded (proc java (["-Xmx512m", "-DPLANTUML_SECURITY_PROFILE=SANDBOX"] ++ jvm ++
          ["-jar", "plantuml.jar", "-charset", "UTF-8", "-tsvg", "-pipe", "-nometadata", "-failfast2"]))
        {std_in = UseHandle input, std_out = UseHandle svg, std_err = UseHandle logHandle}
  case result of
    Nothing -> fail "PlantUML timed out after 20 seconds"
    Just ExitSuccess -> pure ()
    Just code -> do
      message <- withBinaryFile logFile ReadMode (`B.hGet` 4096)
      fail ("PlantUML failed " ++ show code ++ ": " ++ C.unpack message)
  bytes <- readBounded (8 * mib) output
  case XML.parseLBS XML.def (L.fromStrict bytes) of
    Right document | XML.elementName (XML.documentRoot document) ==
      XML.Name "svg" (Just "http://www.w3.org/2000/svg") Nothing -> pure bytes
    _ -> fail "PlantUML did not produce an SVG document"
