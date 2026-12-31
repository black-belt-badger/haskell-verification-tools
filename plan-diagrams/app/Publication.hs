{-# LANGUAGE CApiFFI #-}
{-# LANGUAGE CPP #-}
{-# LANGUAGE OverloadedStrings #-}

module Publication (Publication(..), Scope(..), withPublication) where

import Control.Monad (unless)
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as C
import qualified Data.Set as S
#if defined(linux_HOST_OS)
import Foreign.C.Error (throwErrnoIfMinus1_)
import Foreign.C.String (CString)
import Foreign.C.Types (CInt(..), CUInt(..))
import GHC.Foreign (withCString)
import GHC.IO.Encoding (getFileSystemEncoding)
#endif
import System.Directory (createDirectory, listDirectory)
import System.Exit (die)
import System.FilePath ((</>))
import System.IO (IOMode(ReadMode), withBinaryFile)
import System.IO.Error (catchIOError, isDoesNotExistError)
import System.IO.Temp (withTempDirectory)
import System.Posix.Files (fileMode, getSymbolicLinkStatus, intersectFileModes, isDirectory, isRegularFile, nullFileMode, ownerExecuteMode)

data Publication = WriteTree | CheckTree
data Scope = Repository | Project | ProjectC4

notice :: Scope -> B.ByteString
notice scope = C.pack ("# Generated diagrams\n\nRegenerate with the repository's plan-diagrams " ++ command ++ " --write command.\n")
  where command = case scope of
          Repository -> "build"
          Project -> "compose"
          ProjectC4 -> "compose-c4"

data Entry = Directory | Regular Bool | Other deriving (Eq)

entry :: FilePath -> IO (Maybe Entry)
entry path = catchIOError (Just . classify <$> getSymbolicLinkStatus path) $ \err ->
  if isDoesNotExistError err then pure Nothing else ioError err
  where
    classify status
      | isDirectory status = Directory
      | isRegularFile status = Regular (intersectFileModes (fileMode status) ownerExecuteMode /= nullFileMode)
      | otherwise = Other

matches :: FilePath -> B.ByteString -> IO Bool
matches path expected = do
  actual <- withBinaryFile path ReadMode $ \handle -> B.hGet handle (B.length expected + 1)
  pure (actual == expected)

withPublication :: Scope -> Publication -> FilePath -> (FilePath -> IO ()) -> IO ()
withPublication scope mode project generate = withTempDirectory project ".diagram-publication" $ \work -> do
  let staged = work </> "diagrams"
      derived = project </> "derived"
      subtree = case scope of
        Repository -> "repo"
        _ -> "project"
      leaf = case scope of
        ProjectC4 -> "c4"
        _ -> "diagrams"
      parent = derived </> subtree
      target = parent </> leaf
      relativeTarget = "derived" </> subtree </> leaf
  generate staged
  B.writeFile (staged </> "README.md") (notice scope)
  case mode of
    CheckTree -> do
      checkParent derived
      checkParent parent
      drift <- differences staged target ""
      unless (null drift) (die (unlines (("Diagram drift in " ++ relativeTarget) : drift)))
    WriteTree -> do
      createParent derived
      createParent parent
      existing <- entry target
      case existing of
        Nothing -> moveTree False staged target
        Just Directory -> do
          let marker = target </> "README.md"
          kind <- entry marker
          owned <- if kind == Just (Regular False) then matches marker (notice scope) else pure False
          unless owned (die ("Refusing to replace an unmarked " ++ relativeTarget ++ " tree"))
          moveTree True staged target
        Just _ -> die ("Expected " ++ relativeTarget ++ " to be an owned directory")
  where
    checkParent path = do
      kind <- entry path
      unless (kind == Nothing || kind == Just Directory) (die ("Expected a real directory at " ++ path))
    createParent path = do
      kind <- entry path
      case kind of
        Nothing -> createDirectory path
        Just Directory -> pure ()
        _ -> die ("Expected a real directory at " ++ path)

differences :: FilePath -> FilePath -> FilePath -> IO [String]
differences staged target relative = do
  let expected = staged </> relative
      actual = target </> relative
      label = if null relative then "." else relative
  wanted <- entry expected
  found <- entry actual
  case (wanted, found) of
    (Just Directory, Just Directory) -> do
      names <- S.union <$> (S.fromList <$> listDirectory expected) <*> (S.fromList <$> listDirectory actual)
      concat <$> traverse (differences staged target . (relative </>)) (S.toAscList names)
    (Just (Regular wantedMode), Just (Regular foundMode)) -> do
      same <- B.readFile expected >>= matches actual
      pure (["changed " ++ label | not same] ++ ["changed executable bit " ++ label | wantedMode /= foundMode])
    (Nothing, _) -> pure ["unexpected " ++ label]
    (_, Nothing) -> pure ["missing " ++ label]
    _ -> pure ["changed type " ++ label]

-- Linux exchanges both directory entries in one operation. The old
-- tree then lives in the temporary workspace and can be removed there.
moveTree :: Bool -> FilePath -> FilePath -> IO ()
#if defined(linux_HOST_OS)
moveTree replacing source target = do
  encoding <- getFileSystemEncoding
  let flags = if replacing then renameExchange else renameNoReplace
  withCString encoding source $ \from ->
    withCString encoding target $ \to ->
      throwErrnoIfMinus1_ "publish diagram tree" (renameAt2 atCurrentDirectory from atCurrentDirectory to flags)

foreign import ccall unsafe "renameat2"
  renameAt2 :: CInt -> CString -> CInt -> CString -> CUInt -> IO CInt

foreign import capi "fcntl.h value AT_FDCWD" atCurrentDirectory :: CInt
foreign import capi "linux/fs.h value RENAME_NOREPLACE" renameNoReplace :: CUInt
foreign import capi "linux/fs.h value RENAME_EXCHANGE" renameExchange :: CUInt
#else
moveTree _ _ _ = die "Versioned diagram publication requires Linux"
#endif
