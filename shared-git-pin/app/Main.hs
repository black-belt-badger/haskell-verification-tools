{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import Control.Monad (unless)
import Data.Aeson (Value(..), (.:), (.:?), (.!=), withObject)
import qualified Data.Aeson.Key as Key
import Data.Aeson.Types (Parser, parseEither)
import qualified Data.ByteString as B
import Data.Char (isAscii, isAlphaNum, isHexDigit, toLower)
import Data.List (intercalate, stripPrefix)
import Data.Maybe (catMaybes)
import qualified Data.Set as S
import qualified Data.Yaml as Y
import System.Directory (getFileSize)
import System.Environment (getArgs)
import System.Exit (die)
import System.IO (IOMode(ReadMode), withBinaryFile)
import Verification.Cabal.JSON (uniqueJSON)

data Repo = Repo String String deriving Eq
data GitPin = GitPin { url :: String, commit :: Maybe String, subdirs :: [String] }

main :: IO ()
main = do
  arguments <- getArgs
  case arguments of
    [repository, package, stackFile, stackLock, npmFile, npmLock] ->
      check repository package stackFile stackLock npmFile npmLock
    _ -> die "Usage: shared-git-pin OWNER/REPO NPM_PACKAGE STACK_YAML STACK_LOCK NPM_JSON NPM_LOCK"

check :: String -> String -> FilePath -> FilePath -> FilePath -> FilePath -> IO ()
check repository package stackFile stackLock npmFile npmLock = do
  origin <- maybe (die "Expected a GitHub repository as OWNER/REPO") pure (repoName repository)
  unless (not (null package)) (die "Expected an npm package name")
  stack <- loadYaml stackFile
  deps <- parseAt stackFile (withObject "Stack project" (\o -> o .: "extra-deps" >>= traverse parseGit)) stack
  let candidates = [pin | Just pin <- deps, gitRepo (url pin) == Just origin]
  declared <- case candidates of
    [pin] -> pure pin
    [] -> die (stackFile ++ " extra-deps: missing Git repository " ++ repository ++
      " among " ++ show [url pin | Just pin <- deps])
    _ -> die (stackFile ++ " extra-deps: ambiguous Git repository " ++ repository)
  sha <- checkedPin (stackFile ++ " extra-deps commit") declared
  let wanted = S.fromList (subdirs declared)
  unless (not (S.null wanted) && S.size wanted == length (subdirs declared))
    (die (stackFile ++ " extra-deps subdirs: empty or repeated package subdirectories"))
  lock <- loadYaml stackLock
  pairs <- parseAt stackLock (withObject "Stack lock" (\o -> o .: "packages" >>= traverse parsePair)) lock
  seen <- catMaybes <$> traverse (lockEntry stackLock origin sha wanted) (zip [0 :: Int ..] pairs)
  unless (S.fromList seen == wanted && length seen == S.size wanted)
    (die (stackLock ++ " packages: missing or ambiguous Git lock subdirs. Expected " ++
          show (S.toAscList wanted) ++ ", found " ++ show seen))

  manifest <- loadJson npmFile
  manifestUrl <- parseAt npmFile (dependency package) manifest
  checkNpm (npmFile ++ " dependencies[" ++ package ++ "]") origin sha manifestUrl
  locked <- loadJson npmLock
  (rootUrl, resolvedUrl) <- parseAt npmLock (npmPins package) locked
  checkNpm (npmLock ++ " packages[\"\"].dependencies[" ++ package ++ "]") origin sha rootUrl
  checkNpm (npmLock ++ " packages[node_modules/" ++ package ++ "].resolved") origin sha resolvedUrl
  putStrLn ("Stack and npm agree on " ++ repository ++ " at " ++ sha)

parseGit :: Value -> Parser (Maybe GitPin)
parseGit (Object object) = do
  source <- object .:? "git"
  traverse (\git -> do
    revision <- object .:? "commit"
    one <- object .:? "subdir"
    many <- object .:? "subdirs"
    directories <- case (one,many) of
      (Just _,Just _) -> fail "Both subdir and subdirs are present"
      (Just dir,Nothing) -> pure [dir]
      (Nothing,Just paths) -> pure paths
      (Nothing,Nothing) -> pure ["."]
    pure (GitPin git revision directories)) source
parseGit _ = pure Nothing

parsePair :: Value -> Parser (Maybe GitPin, Maybe GitPin)
parsePair = withObject "locked package" $ \o ->
  (,) <$> (o .:? "original" .!= Null >>= parseGit) <*> (o .:? "completed" .!= Null >>= parseGit)

lockEntry :: FilePath -> Repo -> String -> S.Set String -> (Int, (Maybe GitPin, Maybe GitPin)) -> IO (Maybe String)
lockEntry file origin sha wanted (index,(original,completed))
  | any (\p -> gitRepo (url p) == Just origin) (catMaybes [original,completed]) = do
      source <- side "original" original
      built <- side "completed" completed
      unless (source == built && S.member source wanted)
        (die (loc ++ ".subdir: unexpected or inconsistent package " ++ show [source,built]))
      pure (Just source)
  | otherwise = pure Nothing
  where
    loc = file ++ " packages[" ++ show index ++ "]"
    side label value = do
      let whereAt = loc ++ "." ++ label
      pin <- maybe (die (whereAt ++ ".git: missing Git pin")) pure value
      unless (gitRepo (url pin) == Just origin)
        (die (whereAt ++ ".git: repository conflicts: " ++ show (url pin)))
      actual <- checkedPin (whereAt ++ ".commit") pin
      unless (actual == sha) (die (whereAt ++ ".commit: expected " ++ sha ++ ", found " ++ actual))
      case subdirs pin of
        [directory] -> pure directory
        _ -> die (whereAt ++ ".subdir: expected exactly one subdirectory")

checkedPin :: String -> GitPin -> IO String
checkedPin label pin =
  maybe (die (label ++ ": expected an immutable 40-digit Git commit, found " ++ show (commit pin))) pure
    (commit pin >>= fullSha)

dependency :: String -> Value -> Parser String
dependency name = withObject "package manifest or root package" $ \o -> do
  deps <- o .: "dependencies"
  deps .: Key.fromString name

npmPins :: String -> Value -> Parser (String, String)
npmPins name = withObject "npm lockfile" $ \o -> do
  packages <- o .: "packages"
  root <- packages .: "" >>= dependency name
  installed <- packages .: Key.fromString ("node_modules/" ++ name)
  resolved <- installed .: "resolved"
  pure (root,resolved)

checkNpm :: String -> Repo -> String -> String -> IO ()
checkNpm field origin expected value = do
  (actualRepo, sha) <- maybe (die (field ++ ": expected an immutable GitHub codeload tarball, found " ++ show value)) pure (codeload value)
  unless (actualRepo == origin) (die (field ++ ": repository conflicts: " ++ show value))
  unless (sha == expected) (die (field ++ ": expected " ++ expected ++ ", found " ++ show value))

repoName :: String -> Maybe Repo
repoName value = case parts value of
  [owner, name] | all identifier [owner, name] -> Just (Repo (map toLower owner) (map toLower name))
  _ -> Nothing
  where
    identifier name = not (null name) && name `notElem` [".",".."] &&
      all (\c -> isAscii c && (isAlphaNum c || elem c ("-._" :: String))) name

gitRepo :: String -> Maybe Repo
gitRepo value = do
  path <- stripPrefix "https://github.com/" value
  let trimmed = maybe path reverse (stripPrefix "tig." (reverse path))
  repoName trimmed

codeload :: String -> Maybe (Repo, String)
codeload value = do
  path <- stripPrefix "https://codeload.github.com/" value
  case parts path of
    [owner,repo,"tar.gz",revision] -> (,) <$> repoName (intercalate "/" [owner,repo]) <*> fullSha revision
    _ -> Nothing

parts :: String -> [String]
parts value = case break (== '/') value of
  (first, '/':rest) -> first : parts rest
  (lastPart, _) -> [lastPart]

fullSha :: String -> Maybe String
fullSha text
  | length text == 40 && all isHexDigit text = Just (map toLower text)
  | otherwise = Nothing

parseAt :: FilePath -> (Value -> Parser a) -> Value -> IO a
parseAt file parser = either (die . ((file ++ ": ") ++)) pure . parseEither parser

maxInput :: Int
maxInput = 8 * 1024 * 1024

loadYaml :: FilePath -> IO Value
loadYaml path = do
  size <- getFileSize path
  unless (size <= toInteger maxInput) (die (path ++ ": input exceeds 8 MiB"))
  result <- Y.decodeFileWithWarnings path
  case result of
    Left err -> die (path ++ ": " ++ Y.prettyPrintParseException err)
    Right ([],value) -> pure value
    Right (warnings,_) -> die (path ++ ": ambiguous YAML: " ++ show warnings)

loadJson :: FilePath -> IO Value
loadJson path = do
  bytes <- withBinaryFile path ReadMode (\handle -> B.hGet handle (maxInput + 1))
  unless (B.length bytes <= maxInput) (die (path ++ ": input exceeds 8 MiB"))
  either (die . ((path ++ ": ") ++)) pure (uniqueJSON bytes)
