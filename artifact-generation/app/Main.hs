{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import Atomic (publishTree, withDestinationLock)
import Control.Monad (unless, when)
import Data.Aeson (FromJSON(..), eitherDecodeStrict', withObject, (.:))
import qualified Data.Aeson.KeyMap as KM
import qualified Data.ByteString as B
import Data.List (sort)
import Data.Maybe (catMaybes, isJust)
import qualified Data.Set as S
import System.Directory (copyFile, createDirectory, createDirectoryIfMissing, getCurrentDirectory, listDirectory)
import System.Environment (getArgs)
import System.Exit (ExitCode(..), die)
import System.FilePath ((</>), splitDirectories, takeDirectory)
import System.IO (IOMode(ReadMode), stderr, withBinaryFile)
import System.IO.Error (catchIOError, isDoesNotExistError)
import System.IO.Temp (withSystemTempDirectory, withTempDirectory)
import System.Posix.Files
  ( FileStatus, createLink, fileMode, getSymbolicLinkStatus, intersectFileModes, isDirectory
  , isRegularFile, isSymbolicLink, nullFileMode, ownerExecuteMode, setFileMode
  )
import System.Process (CreateProcess(cwd), proc, withCreateProcess, waitForProcess)
import Verification.Archive.Inventory
  ( Expected(..), Member(..), Problem(..), Reason(..), compareInventory, renderReport, sha256, validPath
  )

data Mode = Check | Update deriving Eq
data Recipe = Recipe Int FilePath FilePath FilePath [String] [FilePath]

instance FromJSON Recipe where
  parseJSON = withObject "artifact generation recipe" $ \o -> do
    unless (KM.size o == 6) (fail "Expected schema, workingDirectory, destination, executable, arguments and outputs")
    Recipe <$> o .: "schema" <*> o .: "workingDirectory" <*> o .: "destination"
      <*> o .: "executable" <*> o .: "arguments" <*> o .: "outputs"

main :: IO ()
main = do
  args <- getArgs
  case args of
    ["check", file] -> generate Check file
    ["update", file] -> generate Update file
    _ -> die "Usage: artifact-generation (check|update) RECIPE.json"

generate :: Mode -> FilePath -> IO ()
generate mode recipe = do
  bytes <- withBinaryFile recipe ReadMode (\handle -> B.hGet handle (256 * 1024 + 1))
  unless (B.length bytes <= 256 * 1024) (die "Artifact generation recipe exceeds 256 KiB")
  Recipe schema working destination executable arguments outputs <- either die pure (eitherDecodeStrict' bytes)
  let owned = S.fromList outputs
      parents = S.fromList (concatMap (takeWhile (/= ".") . iterate takeDirectory . takeDirectory) outputs)
      safePath path = validPath path && ".git" `notElem` splitDirectories path
  unless (schema == 1 && (working == "." || safePath working) && safePath destination &&
          not (null executable) && all (notElem '\NUL') (executable:arguments) &&
          not (null outputs) && all safePath outputs && S.size owned == length outputs &&
          S.disjoint owned parents)
    (die "Invalid artifact generation paths, argument vector or output inventory")
  root <- getCurrentDirectory
  _ <- requireDirectory root working
  parent <- requireDirectory root (takeDirectory destination)
  withSystemTempDirectory "artifact-generation" $ \scratch -> do
    let staged = scratch </> "output"
    createDirectory staged
    status <- withCreateProcess (proc executable (arguments ++ [staged])) {cwd = Just (root </> working)} $
      \_ _ _ child -> waitForProcess child
    case status of
      ExitSuccess -> pure ()
      ExitFailure code -> die ("Generator exited with status " ++ show code)
    let blank = sha256 B.empty
        layout = [Expected path blank Nothing | path <- S.toAscList owned]
    _ <- requireDirectory scratch "output"
    stagedEntries <- stageInventory staged ""
    reject "Staged artifact inventory differs from the declaration" (compareInventory layout stagedEntries)
    expected <- traverse (stagedFile staged) (S.toAscList owned)
    let target = root </> destination
    withDestinationLock (mode == Update) parent $ do
      _ <- requireDirectory root (takeDirectory destination)
      destinationStatus <- optionalStatus target
      case destinationStatus of
        Just actual | not (isDirectory actual) -> die ("Artifact destination must be a real directory: " ++ show destination)
        _ -> pure ()
      installed <- catMaybes <$> traverse (observe target) (S.toAscList owned)
      let drift = compareInventory expected installed
      case mode of
        Check -> reject "Generated artifacts differ from the destination" drift
        Update -> do
          reject "Cannot replace a non-file artifact" [p | p@(Problem _ UnexpectedType) <- drift]
          unless (null drift) $
            install staged parent target destinationStatus owned

optionalStatus :: FilePath -> IO (Maybe FileStatus)
optionalStatus path = catchIOError (Just <$> getSymbolicLinkStatus path) $ \err ->
  if isDoesNotExistError err then pure Nothing else ioError err

requireDirectory :: FilePath -> FilePath -> IO FilePath
requireDirectory root "." = pure root
requireDirectory root relative = descend root (splitDirectories relative)
  where
    descend dir [] = pure dir
    descend dir (part:rest) = do
      let next = dir </> part
      actual <- optionalStatus next
      unless (maybe False isDirectory actual) (die ("Expected a real directory: " ++ show next))
      descend next rest

stageInventory :: FilePath -> FilePath -> IO [Member]
stageInventory root relative = do
  let directory = root </> relative
  names <- sort <$> listDirectory directory
  concat <$> traverse entry names
  where
    entry name = do
      let path = relative </> name
      status <- getSymbolicLinkStatus (root </> path)
      if isDirectory status
        then (Directory path :) <$> stageInventory root path
        else pure [if isRegularFile status then Regular path (sha256 B.empty) False else Unsupported path]

executableBit :: FileStatus -> Bool
executableBit status = intersectFileModes (fileMode status) ownerExecuteMode /= nullFileMode

stagedFile :: FilePath -> FilePath -> IO Expected
stagedFile root path = do
  let file = root </> path
  status <- getSymbolicLinkStatus file
  Expected path <$> (sha256 <$> B.readFile file) <*> pure (Just (executableBit status))

observe :: FilePath -> FilePath -> IO (Maybe Member)
observe root path = descend root (splitDirectories path)
  where
    descend dir [leaf] = do
      let file = dir </> leaf
      status <- optionalStatus file
      case status of
        Nothing -> pure Nothing
        Just actual
          | isRegularFile actual -> Just <$> (Regular path <$> (sha256 <$> B.readFile file) <*> pure (executableBit actual))
          | otherwise -> pure (Just (Unsupported path))
    descend dir (part:rest) = do
      let next = dir </> part
      status <- optionalStatus next
      case status of
        Nothing -> pure Nothing
        Just actual
          | isDirectory actual -> descend next rest
          | otherwise -> pure (Just (Unsupported path))
    descend _ [] = fail "Empty artifact path"

install :: FilePath -> FilePath -> FilePath -> Maybe FileStatus -> S.Set FilePath -> IO ()
install staged parent destination previous owned =
  withTempDirectory parent ".artifact-publication" $ \work -> do
    let candidate = work </> "output"
    createDirectory candidate
    mapM_ (\path -> do
      let target = candidate </> path
      createDirectoryIfMissing True (takeDirectory target)
      copyFile (staged </> path) target) (S.toAscList owned)
    mapM_ (preserve candidate "") previous
    publishTree (isJust previous) candidate destination
  where
    preserve candidate relative status
      | S.member relative owned = pure ()
      | isDirectory status = do
          let old = destination </> relative
              new = candidate </> relative
          createDirectoryIfMissing False new
          children <- listDirectory old
          unless (".git" `notElem` children) (die ("Refusing to replace a tree containing Git metadata: " ++ show relative))
          mapM_ (\child -> do
            let path = relative </> child
            getSymbolicLinkStatus (destination </> path) >>= preserve candidate path) children
          setFileMode new (fileMode status)
      | isRegularFile status || isSymbolicLink status =
          createLink (destination </> relative) (candidate </> relative)
      | otherwise = die ("Unsupported entry in artifact destination: " ++ show relative)

reject :: String -> [Problem] -> IO ()
reject heading problems = when (not (null problems)) $ do
  B.hPutStr stderr (renderReport problems)
  die heading
