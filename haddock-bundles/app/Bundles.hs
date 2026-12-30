module Bundles (unpackBundle, writeBundle, treeFiles) where

import qualified Codec.Archive.Tar as Tar
import qualified Codec.Archive.Tar.Entry as Tar
import qualified Codec.Compression.GZip as GZip
import Control.Monad (unless)
import qualified Data.ByteString.Lazy as LBS
import Data.List (sort)
import qualified Data.Set as Set
import System.Directory (createDirectoryIfMissing, doesDirectoryExist, listDirectory, renameFile)
import System.FilePath
  ( addTrailingPathSeparator, isAbsolute, splitDirectories, takeDirectory, takeFileName, (</>) )
import System.IO.Temp (withTempDirectory)
import System.Posix.Files (getSymbolicLinkStatus, isDirectory, isRegularFile)

treeFiles :: FilePath -> IO [FilePath]
treeFiles root = walk ""
  where
    walk relative = do
      entries <- sort <$> listDirectory (root </> relative)
      concat <$> traverse (visit . (relative </>)) entries
    visit path = do
      -- A caller-supplied tree hasn't passed through unpackBundle. Inspect
      -- entries before descending, including links to directories and loops.
      status <- getSymbolicLinkStatus (root </> path)
      if isDirectory status then walk path else do
        unless (isRegularFile status) (fail ("Expected regular file or directory: " ++ path))
        pure [path]

unpackBundle :: FilePath -> FilePath -> String -> IO FilePath
unpackBundle archive dest top = do
  bytes <- LBS.readFile archive
  let diagnostic = takeFileName archive ++ ": expected only regular files and directories under " ++ top
      extract _ Tar.Done = pure ()
      extract _ (Tar.Fail err) = fail (archive ++ ": " ++ show err)
      extract seen (Tar.Next entry rest) = do
        let path = Tar.entryPath entry
            components = splitDirectories path
        unless (not (isAbsolute path) && take 1 components == [top] &&
                all (`notElem` ["..", "."]) components && '\0' `notElem` path) $
          fail diagnostic
        let target = dest </> path
        case Tar.entryContent entry of
          Tar.Directory -> createDirectoryIfMissing True target
          Tar.NormalFile body _ -> do
            unless (length components > 1 && path `Set.notMember` seen) (fail diagnostic)
            createDirectoryIfMissing True (takeDirectory target)
            LBS.writeFile target body
          _ -> fail diagnostic
        extract (Set.insert path seen) rest
  extract Set.empty (Tar.read (GZip.decompress bytes))
  let root = dest </> top
  exists <- doesDirectoryExist root
  unless exists (fail (archive ++ ": missing " ++ top))
  pure root

writeBundle :: FilePath -> FilePath -> IO ()
writeBundle root output = withTempDirectory (takeDirectory output) "haddock-bundle-" $ \work -> do
  entries <- collect "" root
  let archive = work </> takeFileName output
  LBS.writeFile archive (GZip.compress (Tar.write entries))
  renameFile archive output
  where
    top = takeFileName root
    collect relative path = do
      directory <- doesDirectoryExist path
      let filename = top </> relative
          name = if directory then addTrailingPathSeparator filename else filename
      tarPath <- either fail pure (Tar.toTarPath directory name)
      if directory
        then do
          children <- sort <$> listDirectory path
          entries <- concat <$> traverse (\child -> collect (relative </> child) (path </> child)) children
          pure (entry tarPath Tar.Directory 0o755 : entries)
        else do
          contents <- LBS.readFile path
          pure [entry tarPath (Tar.NormalFile contents (LBS.length contents)) 0o644]
    entry path contents mode = (Tar.simpleEntry path contents)
      { Tar.entryPermissions = mode, Tar.entryTime = 0, Tar.entryFormat = Tar.UstarFormat }
