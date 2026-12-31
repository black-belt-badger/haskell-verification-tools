{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import Bundles (treeFiles, unpackBundle, writeBundle)
import Control.Exception (IOException, catch, try)
import Control.Monad (foldM, forM_, unless, when)
import Coverage (checkCoverage)
import PublishedDocs (checkPublished)
import Data.Aeson (FromJSON(..), eitherDecodeFileStrict', withObject, (.:), (.:?))
import qualified Data.ByteString as BS
import Data.Char (isDigit, toLower)
import Data.IORef (newIORef, readIORef, modifyIORef')
import Data.List (find, isInfixOf, isPrefixOf, isSuffixOf, stripPrefix)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import qualified Data.Text as T
import qualified Data.Text.Encoding as UTF8
import Data.Text.Encoding.Error (lenientDecode)
import qualified Data.Text.IO as Text
import LinkFixtures (linkFixtures)
import DocLinks (Links(..), localReference, localTarget, parsePage, percentDecode, reference, unescapeHtml)
import GHC.IO.Encoding (setFileSystemEncoding, setLocaleEncoding)
import System.Directory
  ( canonicalizePath, copyFile, createDirectoryIfMissing, doesDirectoryExist, doesFileExist, getFileSize, removeFile )
import System.Environment (getArgs)
import System.Exit (die)
import System.FilePath
  ( (</>), hasTrailingPathSeparator, isAbsolute, makeRelative, splitDirectories
  , takeDirectory, takeExtension, takeFileName )
import System.IO (hSetEncoding, stderr, stdout, utf8)
import System.IO.Error (ioeGetErrorString)
import System.IO.Temp (withSystemTempDirectory, withTempDirectory)

data Policy = Policy String [Package] [FilePath] (Map.Map String [String])
data Package = Package
  { packageName :: String
  , publicModules :: [String]
  , pathsPage :: FilePath
  , privateLink :: PrivateLink
  , crossLinks :: [CrossLink]
  }

data PrivateLink = PrivateLink
  { privateFile :: FilePath
  , linkPage :: FilePath
  , requiredLink :: String
  , oldTarget :: String
  , privateIdentifier :: Maybe String
  }

data CrossLink = CrossLink FilePath String String
newtype SearchEntry = SearchEntry String
data Bundle = Bundle { bundleName :: String, bundleRoot :: FilePath, bundlePackage :: Package, pairedPrefix :: String }

instance FromJSON Policy where
  parseJSON = withObject "bundle policy" $ \o ->
    Policy <$> o .: "pairedPrefix" <*> o .: "packages" <*> o .: "requiredAssets" <*> o .: "baseMethods"

instance FromJSON Package where
  parseJSON = withObject "package policy" $ \o ->
    Package <$> o .: "name" <*> o .: "publicModules" <*> o .: "pathsPage"
            <*> o .: "privateLink" <*> o .: "crossLinks"

instance FromJSON PrivateLink where
  parseJSON = withObject "private link policy" $ \o ->
    PrivateLink <$> o .: "file" <*> o .: "page" <*> o .: "requiredLink"
                <*> o .: "oldTarget" <*> o .:? "identifier"

instance FromJSON CrossLink where
  parseJSON = withObject "cross-package link policy" $ \o ->
    CrossLink <$> o .: "page" <*> o .: "package" <*> o .: "target"

instance FromJSON SearchEntry where
  parseJSON = withObject "search index entry" $ \o -> SearchEntry <$> o .: "link"

require :: Bool -> String -> IO ()
require ok text = unless ok (fail text)

withoutSuffix :: String -> String -> String
withoutSuffix suffix str
  | suffix `isSuffixOf` str = take (length str - length suffix) str
  | otherwise = str

modulePage :: String -> FilePath
modulePage name = map (\x -> if x == '.' then '-' else x) name ++ ".html"

pageSuffix, linkSuffix :: FilePath -> Bool
pageSuffix path = map toLower (takeExtension path) `elem` [".md", ".html", ".htm", ".svg"]
linkSuffix path = pageSuffix path || map toLower (takeExtension path) == ".css"

resolveLink :: [Bundle] -> Bundle -> Bool -> FilePath -> String -> IO (Maybe (Bundle, FilePath, String))
resolveLink available current defer page url =
  let (path, fragment, external) = reference url
      relative target origin relativePath = do
        file <- localTarget (bundleRoot target) origin url relativePath
        pure (Just (target, file, percentDecode fragment))
  in case stripPrefix ("/package/" ++ pairedPrefix current) path of
    Just packagePath ->
      let (nameSuffix, rest) = break (== '/') packagePath
          name = pairedPrefix current ++ nameSuffix
      in case find ((== name) . bundleName) available of
        Just target | Just docPath <- stripPrefix "/docs/" rest ->
          relative target (bundleRoot target </> "index.html") docPath
        Just _ | null rest -> pure Nothing
        _ | defer -> pure Nothing
        _ -> fail (takeFileName page ++ ": unknown package in " ++ url)
    _ | external || "/" `isPrefixOf` path -> pure Nothing
      | otherwise -> relative current page path

includeTargets :: Bundle -> FilePath -> IO ()
includeTargets bundle source = do
  pages <- treeFiles (bundleRoot bundle)
  visit Set.empty (map (bundleRoot bundle </>) (filter linkSuffix pages))
  where
    visit _ [] = pure ()
    visit visited (page:rest)
      | Set.member page visited = visit visited rest
      | otherwise = do
          found <- parsePage page
          next <- traverse (include page) (Set.toAscList (urls found))
          visit (Set.insert page visited) ([target | Just target <- next, linkSuffix target] ++ rest)
    include page url = do
      resolved <- resolveLink [bundle] bundle True page url
      case resolved of
        Nothing -> pure Nothing
        Just (_, target, _) -> do
          exists <- doesFileExist target
          unless exists $ do
            let rel = makeRelative (bundleRoot bundle) target
            original <- localTarget source (source </> "index.html") url rel
            hasOriginal <- doesFileExist original
            require hasOriginal (makeRelative (bundleRoot bundle) page ++ " links to missing source file " ++ rel)
            createDirectoryIfMissing True (takeDirectory target)
            copyFile original target
          pure (Just target)

editPage :: FilePath -> (T.Text -> IO T.Text) -> IO ()
editPage page transform = Text.readFile page >>= transform >>= Text.writeFile page

-- Haddock writes one generated Contents link with this label. Change only
-- its href and retain surrounding whitespace and the rest of the page.
repairContents :: T.Text -> FilePath -> IO ()
repairContents old page = editPage page $ \markup -> do
  let pieces = T.splitOn old markup
      isContents suffix = case T.stripPrefix ">" (T.stripStart suffix) of
        Just body -> case T.stripPrefix "Contents" (T.stripStart body) of
          Just close -> "</a" `T.isPrefixOf` T.stripStart close
          Nothing -> False
        Nothing -> False
      count = length (filter isContents (drop 1 pieces))
  require (count == 1) (takeFileName page ++ ": expected one Haddock Contents link")
  pure (T.concat (take 1 pieces ++ map (\text ->
    (if isContents text then "href=\"index.html\"" else old) <> text) (drop 1 pieces)))

repairLinks :: Map.Map String [String] -> String -> Bundle -> Maybe FilePath -> IO ()
repairLinks methods base bundle privateSource = do
  let root = bundleRoot bundle
      package = bundlePackage bundle
      priv = privateLink package
      modules = publicModules package
      title = bundleName bundle ++ " module contents"
      moduleList = joinLines ["<li><a href=\"" ++ modulePage m ++ "\">" ++ m ++ "</a></li>" | m <- modules]
      oldHref = T.pack ("href=\"/package/" ++ bundleName bundle ++ "\"")
      localOld = T.replace "$package" (T.pack (bundleName bundle)) (T.pack (oldTarget priv))
      replaceHref old new = T.replace ("href=\"" <> old <> "\"") ("href=\"" <> new <> "\"")
  Text.writeFile (root </> "index.html") . T.pack $
    "<!doctype html><html lang=\"en\"><meta charset=\"utf-8\"><title>" ++ title ++
    "</title><h1>" ++ title ++ "</h1><ul>" ++ moduleList ++ "</ul><p><a href=\"doc-index.html\">Symbol index</a></p></html>\n"
  forM_ ("doc-index.html" : map modulePage modules) (repairContents oldHref . (root </>))
  case (privateIdentifier priv, privateSource) of
    (Just identifier, Just private) -> do
      copyFile private (root </> privateFile priv)
      editPage (root </> linkPage priv) $ \text -> do
        let prefix = "<span class=\"hs-identifier\""
            chunks = T.splitOn prefix text
            isPrivate chunk =
              let noWhitespace = T.stripStart chunk
              in (">" <> T.pack identifier <> "</span") `T.isPrefixOf` noWhitespace
            count = length (filter isPrivate (drop 1 chunks))
            wrap chunk
              | isPrivate chunk =
                  let (label, end) = T.breakOn "</span" chunk
                      (close, rest) = T.breakOn ">" end
                  in "<a href=\"" <> T.pack (requiredLink priv) <> "\">" <>
                     prefix <> label <> close <> "></a>" <> T.drop 1 rest
              | otherwise = prefix <> chunk
        require (count == 1) "Expected one private module import in the source page"
        pure (T.concat (take 1 chunks ++ map wrap (drop 1 chunks)))
    (Nothing, Nothing) -> pure ()
    _ -> fail "The package policy and --private-source must agree"
  pages <- treeFiles root
  forM_ [page | page <- pages, takeDirectory page == ".", takeExtension page == ".html",
                page /= "index.html", page /= "doc-index.html"] $ \page ->
    editPage (root </> page) $ \markup -> do
      let replacements = [(T.pack ("#v:" ++ method), T.pack (base ++ "/" ++ provider ++ ".html#v:" ++ method))
                          | (provider, group) <- Map.toList methods, method <- group]
          withMethods = foldr (uncurry replaceHref) markup replacements
          newTarget = T.pack (privateFile priv)
      pure (replaceHref localOld newTarget withMethods)
  where joinLines [] = ""
        joinLines (x:xs) = foldl (\acc line -> acc ++ "\n" ++ line) x xs

dropPaths :: Bundle -> IO ()
dropPaths bundle = do
  let root = bundleRoot bundle
      generated = pathsPage (bundlePackage bundle)
  exists <- doesFileExist (root </> generated)
  when exists $ do
    pages <- treeFiles root
    forM_ [path | path <- pages, path /= generated, linkSuffix path || takeExtension path == ".json"] $ \path -> do
      text <- if takeExtension path `elem` [".css", ".svg"]
        then unwords . Set.toList . urls <$> parsePage (root </> path)
        else T.unpack <$> Text.readFile (root </> path)
      require (not (takeFileName generated `isInfixOf` percentDecode (unescapeHtml text)))
        (path ++ " still references " ++ takeFileName generated)
    removeFile (root </> generated)

checkMachinePaths :: Bundle -> IO ()
checkMachinePaths bundle = do
  pages <- treeFiles (bundleRoot bundle)
  forM_ pages $ \page -> do
    text <- BS.readFile (bundleRoot bundle </> page)
    let decoded = map toLower (percentDecode (unescapeHtml (T.unpack (UTF8.decodeUtf8With lenientDecode text))))
    require (not (any (`isInfixOf` decoded) ["/home/", "/users/", "/root/", "/tmp/", "/var/tmp/"]))
      (takeFileName (bundleRoot bundle) ++ "/" ++ page ++ ": reviewer-machine path")

svgFragment :: String -> Maybe String
svgFragment fragment
  | any (`isPrefixOf` name) ["xywh=", "t="] = Nothing
  | "svgView(" `isPrefixOf` name && ")" `isSuffixOf` name = Nothing
  | otherwise = Just name
  where
    name = cut fragment
    cut [] = []
    cut s@(x:xs) | "&t=" `isPrefixOf` s = ""
                 | otherwise = x : cut xs

newPageReader :: IO (FilePath -> IO Links)
newPageReader = do
  cache <- newIORef Map.empty
  let document path = do
        known <- readIORef cache
        case Map.lookup path known of
          Just result -> pure result
          Nothing -> do
            result <- parsePage path
            modifyIORef' cache (Map.insert path result)
            pure result
  pure document

checkAnchor :: (FilePath -> IO Links) -> String -> String -> FilePath -> String -> IO ()
checkAnchor document label url file fragment = do
  let anchor = if map toLower (takeExtension file) == ".svg" then svgFragment fragment else Just fragment
  when (not (null fragment)) $ forM_ anchor $ \name -> do
    require (pageSuffix file) (label ++ ": unsupported fragment target " ++ url)
    found <- document file
    require (Set.member name (ids found)) (label ++ ": missing anchor " ++ url)

-- treeFiles rejects symlinks before any page is read. Walk decoded components
-- inside this stable tree, never leaving it even for a path that comes back.
markdownTarget :: FilePath -> FilePath -> String -> IO (Maybe (FilePath, String))
markdownTarget root label url = do
  local <- either (fail . problem) pure (localReference url)
  traverse resolve local
  where
    page = root </> label
    problem message = label ++ ": " ++ message ++ " " ++ url
    step parent part = do
      directory <- doesDirectoryExist parent
      require directory (problem "broken local link")
      case part of
        "." -> pure parent
        ".." -> do
          require (parent /= root) (problem "link outside root")
          pure (takeDirectory parent)
        _ -> pure (parent </> part)
    resolve (path, fragment) = do
      require (not (isAbsolute path)) (problem "absolute local path")
      target <- if null path then pure page
                else foldM step (takeDirectory page) (splitDirectories path)
      directory <- doesDirectoryExist target
      if directory
        then require (null fragment) (problem "directory fragment")
        else do
          file <- doesFileExist target
          require (file && not (hasTrailingPathSeparator path)) (problem "broken local link")
      pure (target, fragment)

checkMarkdown :: FilePath -> IO ()
checkMarkdown directory = do
  exists <- doesDirectoryExist directory
  require exists ("Expected an extracted directory: " ++ directory)
  root <- canonicalizePath directory
  files <- treeFiles root
  let pages = filter ((== ".md") . map toLower . takeExtension) files
  require (not (null pages)) ("No Markdown files in " ++ directory)
  document <- newPageReader
  forM_ pages $ \label -> do
    found <- document (root </> label)
    forM_ (Set.toAscList (urls found)) $ \url -> do
      local <- markdownTarget root label url
      forM_ local (uncurry (checkAnchor document label url))
  let count = length pages
  putStrLn (directory ++ ": checked " ++ show count ++ if count == 1 then " Markdown file" else " Markdown files")

checkBundles :: [FilePath] -> [Bundle] -> IO ()
checkBundles assets bundles = do
  forM_ bundles checkMachinePaths
  document <- newPageReader
  let checkLink bundle page url = do
        target <- resolveLink bundles bundle False page url
        forM_ target $ \(_, file, fragment) -> do
          let label = makeRelative (bundleRoot bundle) page
          exists <- doesFileExist file
          require exists (label ++ ": broken required link " ++ url)
          when (pageSuffix file) (checkAnchor document label url file fragment)
  forM_ bundles $ \bundle -> do
    let name = bundleName bundle
        root = bundleRoot bundle
        package = bundlePackage bundle
        priv = privateLink package
        requiredLinkIn page url = do
          exists <- doesFileExist (root </> page)
          require exists (name ++ ": broken required link " ++ page)
          found <- document (root </> page)
          require (Set.member url (urls found)) (page ++ ": missing required link " ++ url)
    pages <- treeFiles root
    require (all (\path -> takeDirectory path /= "src" ||
                    not ("Paths_" `isPrefixOf` takeFileName path) || takeExtension path /= ".html") pages)
      (name ++ ": unexpected generated Paths page")
    forM_ assets $ \asset -> do
      size <- getFileSize (root </> asset)
      require (size > 0) (name ++ ": empty " ++ asset)
    requiredLinkIn "doc-index.html" "index.html"
    forM_ (publicModules package) $ \name' -> do
      let page = modulePage name'
      requiredLinkIn "index.html" page
      requiredLinkIn page ("src/" ++ name' ++ ".html")
      requiredLinkIn page "index.html"
    requiredLinkIn (linkPage priv) (requiredLink priv)
    forM_ (crossLinks package) $ \(CrossLink page peer target) -> do
      other <- maybe (fail ("Missing paired package " ++ peer)) pure
                 (find ((== peer) . packageName . bundlePackage) bundles)
      requiredLinkIn page ("/package/" ++ bundleName other ++ "/docs/" ++ target)
    let documents = filter linkSuffix pages
    forM_ documents $ \page -> do
      found <- document (root </> page)
      forM_ (Set.toAscList (urls found)) (checkLink bundle (root </> page))
    let index = root </> "doc-index.json"
    entries <- either fail pure =<< (eitherDecodeFileStrict' index :: IO (Either String [SearchEntry]))
    require (not (null entries)) (name ++ ": empty search index")
    forM_ entries $ \(SearchEntry link) -> checkLink bundle index link
    putStrLn (name ++ ": checked " ++ show (length documents) ++ " documents and " ++ show (length entries) ++ " search entries")

packageFor :: [Package] -> String -> IO Package
packageFor packages name = maybe (fail ("Unknown package archive: " ++ name)) pure $
  find (\p -> case stripPrefix (packageName p ++ "-") name of
      Just (x:_) -> isDigit x
      _ -> False) packages

packBundle :: Policy -> FilePath -> FilePath -> FilePath -> Maybe FilePath -> String -> IO ()
packBundle (Policy prefix packages _ methods) source generated output private base = do
  let name = withoutSuffix ".tar.gz" (takeFileName source)
      top = name ++ "-docs"
  package <- packageFor packages name
  require (takeFileName generated == top ++ ".tar.gz") "Generated Haddock tarball does not match the source archive"
  withSystemTempDirectory "haddock-pack-" $ \work -> do
    stage <- canonicalizePath work
    sourceRoot <- unpackBundle source stage name
    docs <- unpackBundle generated stage top
    let bundle = Bundle name docs package prefix
    copyFile (sourceRoot </> "LICENSE") (docs </> "LICENSE")
    repairLinks methods ("/package/base-" ++ base ++ "/docs") bundle private
    includeTargets bundle sourceRoot
    dropPaths bundle
    checkMachinePaths bundle
    writeBundle docs output

checkArchives :: Policy -> Bool -> [FilePath] -> IO ()
checkArchives (Policy prefix packages assets _) regress archives =
  withSystemTempDirectory "haddock-check-" $ \work -> do
    stage <- canonicalizePath work
    require (not (null archives)) "Supply the documentation archives"
    bundles <- traverse (load stage) archives
    require (Set.fromList (map (packageName . bundlePackage) bundles) == Set.fromList (map packageName packages) &&
             length bundles == length packages) "Supply one documentation archive per package in the policy"
    checkBundles assets bundles
    when regress (mapM_ (regression assets bundles) bundles)
  where
    load stage archive = do
      let file = takeFileName archive
          name = withoutSuffix "-docs.tar.gz" file
          top = name ++ "-docs"
      require ("-docs.tar.gz" `isSuffixOf` file) ("Expected documentation archive: " ++ file)
      package <- packageFor packages name
      root <- unpackBundle archive stage top
      pure (Bundle name root package prefix)

regression :: [FilePath] -> [Bundle] -> Bundle -> IO ()
regression assets allBundles bundle = do
  let root = bundleRoot bundle
      probe = root </> "encoded-path-probe.html"
  Text.writeFile probe "<p>&#47;home/reviewer/install</p>"
  expect "reviewer-machine path"
  removeFile probe
  forM_ (publicModules (bundlePackage bundle)) $ \name -> do
    let source = root </> "src" </> name ++ ".html"
    content <- BS.readFile source
    removeFile source
    expect "broken required link"
    BS.writeFile source content
  putStrLn (bundleName bundle ++ ": machine-path and missing-Source regressions refused")
  withSystemTempDirectory "haddock-regression-" $ \scratch ->
    withTempDirectory root "manual-links-" $ \fixture -> do
      let validate extracted = checkBundles assets (map (substitute extracted) allBundles)
          substitute extracted original
            | bundleName original == bundleName bundle = original {bundleRoot = extracted}
            | otherwise = original
          archive = scratch </> "round-trip.tar.gz"
          source = scratch </> "manual-source"
          roundTrip = do
            includeTargets bundle source
            writeBundle root archive
            unpackBundle archive (scratch </> "extracted") (takeFileName root)
      linkFixtures (bundleName bundle) source fixture (takeFileName fixture) roundTrip validate
        (\extracted diagnostic -> expectFailure diagnostic (validate extracted))
  where
    expect diagnostic = expectFailure diagnostic (checkBundles assets allBundles)

expectFailure :: String -> IO () -> IO ()
expectFailure diagnostic action = do
  result <- try action
  case result of
    Left err -> require (diagnostic `isInfixOf` ioeGetErrorString (err :: IOException))
      ("Unexpected regression diagnostic: " ++ show err)
    Right () -> fail ("Checker accepted a bundle with " ++ diagnostic)

data PackOptions = PackOptions (Maybe FilePath) String

packOptions :: PackOptions -> [String] -> IO PackOptions
packOptions options [] = pure options
packOptions (PackOptions Nothing base) ("--private-source":path:rest) =
  packOptions (PackOptions (Just path) base) rest
packOptions (PackOptions private _) ("--base-version":version:rest) =
  packOptions (PackOptions private version) rest
packOptions _ _ = fail "Expected --private-source FILE or --base-version VERSION"

run :: [String] -> IO ()
run ["check-markdown", directory] = checkMarkdown directory
run ["check-published", policy, "--offline", fixture] = checkPublished policy (Just fixture)
run ["check-published", policy, "--live"] = checkPublished policy Nothing
run ("--policy":file:command:args) = do
  policy <- either fail pure =<< eitherDecodeFileStrict' file
  case (command, args) of
    ("check-coverage", descriptor:component:revision:target:compiler:options) -> do
      let Policy _ packages _ _ = policy
          modulesFor name = case filter ((== name) . packageName) packages of
            [entry] -> pure (publicModules entry)
            _ -> fail ("Expected exactly one policy package named " ++ name)
      checkCoverage modulesFor descriptor component revision target compiler options
    ("pack", source:generated:output:options) -> do
      PackOptions private base <- packOptions (PackOptions Nothing "4.20.2.0") options
      packBundle policy source generated output private base
    ("check", _) -> checkArchives policy ("--regression" `elem` args) (filter (/= "--regression") args)
    _ -> usage
run _ = usage

usage :: IO a
usage = die ("Usage: haddock-bundles check-markdown ROOT\n" ++
             "       haddock-bundles check-published POLICY (--offline RESPONSES | --live)\n" ++
             "       haddock-bundles --policy FILE check-coverage DESCRIPTOR COMPONENT REVISION TARGET COMPILER [--flag NAME=BOOL] [--exclude MODULE] [--generated DIRECTORY]\n" ++
             "       haddock-bundles --policy FILE pack SOURCE GENERATED OUTPUT [--private-source FILE] [--base-version VERSION]\n" ++
             "       haddock-bundles --policy FILE check ARCHIVE... [--regression]")

main :: IO ()
main = do
  setFileSystemEncoding utf8
  setLocaleEncoding utf8
  mapM_ (`hSetEncoding` utf8) [stdout, stderr]
  args <- getArgs
  run args `catch` \err -> die ("Documentation check failed: " ++ ioeGetErrorString (err :: IOException))
