module Main (main) where

import Codec.Compression.GZip (compress)
import Control.Monad (forM_, unless, void, when)
import qualified Data.ByteString as B
import qualified Data.ByteString.Lazy as L
import Data.List (isInfixOf, sort)
import SourceArchive (againstSource, fileNames, stageArchive)
import System.Directory (createDirectory, createDirectoryIfMissing, doesPathExist, executable, getPermissions)
import System.Environment (getProgName, unsetEnv)
import System.FilePath ((</>), takeDirectory)
import System.IO (IOMode(ReadWriteMode), hFlush, withBinaryFile)
import System.IO.Error (tryIOError)
import System.IO.Temp (withSystemTempDirectory)
import System.Posix.Files (createNamedPipe, setFileMode)
import System.Process (callProcess)
import System.Timeout (timeout)

mib :: Int
mib = 1024 * 1024

-- Keep the source manifest independent of the candidate's TAR headers.
type Files = [(FilePath, B.ByteString)]
type Candidate = FilePath -> IO ()

fixture :: String -> Files -> Candidate -> Maybe String -> IO ()
fixture label files make refusal = do
  result <- timeout 15000000 $ withSystemTempDirectory "family parity" $ \root -> do
    let source = root </> "pkg"
        stage = root </> "stage"
        archive = root </> "case.gz"
    forM_ files $ \(name, bytes) -> do
      let path = source </> name
      createDirectoryIfMissing True (takeDirectory path)
      B.writeFile path bytes
      setFileMode path 0o644
    make root
    outcome <- tryIOError $ do
      checked <- againstSource source "pkg" (map fst files) archive
      createDirectory stage
      void (stageArchive stage checked)
      pure (fileNames checked)
    case (refusal, outcome) of
      (Nothing, Right stagedFiles) -> do
        unless (stagedFiles == sort (map (("pkg" </>) . fst) files)) $
          fail (label ++ ": wrong inventory")
        forM_ files $ \(name, expected) -> do
          actual <- B.readFile (stage </> "pkg" </> name)
          unless (actual == expected) $ fail (label ++ ": staged bytes differ for " ++ name)
          sourceMode <- executable <$> getPermissions (source </> name)
          stagedMode <- executable <$> getPermissions (stage </> "pkg" </> name)
          unless (sourceMode == stagedMode) $ fail (label ++ ": executable flag changed")
      (Just reason, Left err) | reason `isInfixOf` show err -> do
        staged <- doesPathExist stage
        when staged $ fail (label ++ ": staged a rejected archive")
      (_, Left err) -> fail (label ++ ": unexpected error " ++ show err)
      (Just reason, Right _) -> fail (label ++ ": expected " ++ reason)
  unless (result == Just ()) $ fail (label ++ ": timeout")
  putStrLn ("PASS " ++ label ++ maybe " accepted" (" rejected: " ++) refusal)

-- GNU tar writes the headers independently of either Haskell reader.
pack :: [FilePath] -> (B.ByteString -> B.ByteString) -> Candidate
pack names encode root = do
  let tar = root </> "case.tar"
  callProcess "tar" (["--format=ustar", "--blocking-factor=1", "--no-recursion",
    "--hard-dereference", "--owner=0", "--group=0", "--mtime=@0", "-cf", tar,
    "-C", root, "--"] ++ map ("pkg" </>) names)
  B.readFile tar >>= B.writeFile (root </> "case.gz") . encode

gzip :: B.ByteString -> B.ByteString
gzip = L.toStrict . compress . L.fromStrict

-- Add a zero-terminated gzip comment to vary only the compressed size.
comment :: Int -> B.ByteString -> B.ByteString
comment size bytes =
  let gz = gzip bytes
  in B.take 3 gz <> B.singleton 16 <> B.take 6 (B.drop 4 gz) <>
     B.replicate (size - B.length gz - 1) 97 <> B.singleton 0 <> B.drop 10 gz

cancel :: IO ()
cancel = withSystemTempDirectory "family pipe" $ \root -> do
  let fifo = root </> "input"
  createNamedPipe fifo 0o600
  withBinaryFile fifo ReadWriteMode $ \writer -> do
    B.hPut writer (B.pack [31,139,8])
    hFlush writer
    result <- timeout 500000 (againstSource root "pkg" ["file"] fifo)
    case result of
      Nothing -> putStrLn "PASS cancelled incomplete FIFO read"
      Just _ -> fail "incomplete pipe accepted"

main :: IO ()
main = do
  unsetEnv "TAR_OPTIONS"
  family <- getProgName
  unless (family `elem` ["sec-edgar","ollama"]) $ fail "unexpected reviewer name"
  let choose sec ollama = if family == "sec-edgar" then sec else ollama
      small = B.singleton 42
      one = [("file", small)]
      names = map fst
      regular n = [("d" ++ show i </> "file", small) | i <- [1..n :: Int]]
      run label files = fixture label files (pack (names files) gzip)
      heavy = regular 128
      dirs = map (takeDirectory . fst) heavy
      compressed = choose "Oversized compressed archive" "compressed input exceeds 8 MiB"
      expanded n raw = gzip (raw <> B.replicate (n - B.length raw) 0)
  putStrLn ("Reviewer: " ++ family)
  run "128 files" heavy Nothing
  run "129 files" (regular 129) (choose Nothing (Just "more than 128 regular TAR files"))
  fixture "256 headers" heavy (pack (dirs ++ names heavy) gzip) Nothing
  fixture "257 headers" heavy (pack ("" : dirs ++ names heavy) gzip)
    (Just (choose "Too many TAR archive members" "more than 256 TAR member headers"))
  fixture "duplicate" one (pack ["file","file"] gzip) (Just "Duplicate archive path: pkg/file")
  fixture "missing" (one ++ [("required",small)]) (pack ["file"] gzip) (Just "Missing archive paths")
  fixture "changed" one (\root -> do
    pack ["file"] gzip root
    B.writeFile (root </> "pkg/file") (B.singleton 43)) (Just "Archive contents differ: pkg/file")
  fixture "truncated gzip" one (pack ["file"] (B.init . gzip)) (Just "Invalid gzip stream")
  fixture "executable" one (\root -> setFileMode (root </> "pkg/file") 0o755 >> pack ["file"] gzip root)
    (choose (Just "Nonportable TAR mode") Nothing)
  run "16 MiB file" [("file", B.replicate (16*mib) 0)] Nothing
  run "16 MiB + 1 file" [("file", B.replicate (16*mib+1) 0)]
    (Just (choose "Oversized TAR member" "TAR member exceeds 16 MiB"))
  fixture "32 MiB TAR" one (pack ["file"] (expanded (32*mib))) Nothing
  fixture "32 MiB + 1 TAR" one (pack ["file"] (expanded (32*mib+1)))
    (Just (choose "Oversized TAR archive" "expanded TAR exceeds 32 MiB"))
  forM_ [8*mib, 8*mib+1, 33*mib, 33*mib+1] $ \size ->
    fixture (show size ++ " gzip bytes") one (pack ["file"] (comment size))
      (if size > choose 33 8 * mib then Just compressed else Nothing)
  cancel
