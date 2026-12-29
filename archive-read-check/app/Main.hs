module Main (main) where

import Control.Concurrent.Async (concurrently)
import Control.Exception (bracket, finally, onException)
import Control.Monad (forM, forM_, unless, void)
import qualified Data.ByteString as BS
import qualified Data.ByteString.Char8 as BSC
import qualified Data.ByteString.Lazy as LBS
import Data.List (isInfixOf, isPrefixOf, stripPrefix)
import Data.Maybe (fromMaybe, mapMaybe)
import Paths_archive_read_check (getDataFileName)
import System.Directory
  ( canonicalizePath, copyFile, createDirectory, doesPathExist, getFileSize, listDirectory )
import System.Environment (getArgs, getEnvironment)
import System.Exit (ExitCode(..), die)
import System.FilePath ((</>))
import System.IO (BufferMode(NoBuffering), IOMode(..), hClose, hGetContents', hPutStr, hSetBuffering, hSetEncoding, readFile', utf8, withBinaryFile, withFile)
import System.IO.Error (catchIOError, isDoesNotExistError)
import System.IO.Temp (withSystemTempDirectory, withTempFile)
import System.Posix.Files (createNamedPipe)
import System.Posix.IO (OpenFileFlags(cloexec), OpenMode(ReadWrite, WriteOnly), closeFd, defaultFileFlags, fdToHandle, openFd)
import System.Posix.Signals (sigKILL, signalProcessGroup)
import System.Process
  ( CreateProcess(..), StdStream(..), createProcess, getPid, proc, waitForProcess )
import System.Timeout (timeout)
import Text.Read (readMaybe)

data Inputs = Inputs
  { reviewer :: FilePath
  , sourceRoot :: FilePath
  , archiveTop :: FilePath
  , inventoryPath :: FilePath
  , sourceArchive :: FilePath
  }

data Mode = Direct | PrivateCopy

label :: Mode -> String
label Direct = "direct"
label PrivateCopy = "private-copy"

compressedLimit :: Integer
compressedLimit = 33 * 1024 * 1024

oversizedTail :: BS.ByteString
oversizedTail = BS.pack [1..127]

require :: Bool -> String -> IO ()
require ok message = unless ok (die message)

bounded :: String -> IO a -> IO a
bounded description action = do
  result <- timeout (60 * 1000000) action
  maybe (die ("Timed out: " ++ description)) pure result

withVariables :: [(String, String)] -> [(String, String)] -> [(String, String)]
withVariables overrides inherited =
  overrides ++ filter ((`notElem` map fst overrides) . fst) inherited

type Run = (ExitCode, String, String)

-- Spool each stream to a file so cleanup never waits on inherited pipes.
-- Like the Quint runner, each invocation owns a process group.
runCommand :: FilePath -> CreateProcess -> IO Run
runCommand work command =
  withTempFile work "command.stdout" $ \stdoutPath stdoutHandle ->
    withTempFile work "command.stderr" $ \stderrPath stderrHandle -> do
      let spec = command
            { std_in = NoStream, std_out = UseHandle stdoutHandle, std_err = UseHandle stderrHandle
            , create_group = True }
          start = do
            (_, _, _, child) <- createProcess spec
            pid <- getPid child
            pure (child, pid)
          stop (child, pid) =
            let killGroup group = signalProcessGroup sigKILL group `catchIOError` \err ->
                  unless (isDoesNotExistError err) (ioError err)
            in mapM_ killGroup pid `finally` void (waitForProcess child)
      status <- bracket start stop (waitForProcess . fst)
      hClose stdoutHandle
      hClose stderrHandle
      (,,) status <$> readFile' stdoutPath <*> readFile' stderrPath

commandSucceeded :: FilePath -> String -> CreateProcess -> IO String
commandSucceeded work description command = do
  (status, out, err) <- bounded description (runCommand work command)
  require (status == ExitSuccess) (description ++ " failed: " ++ err)
  pure out

digest :: FilePath -> FilePath -> IO String
digest work path = do
  output <- commandSucceeded work "archive digest" (proc "sha256sum" ["--zero", "--", path])
  case words output of
    checksum : _ -> pure checksum
    _ -> die "Missing archive digest"

atLimit :: FilePath -> FilePath -> IO ()
atLimit archive target = do
  size <- getFileSize archive
  let padding = compressedLimit - size - 21
  require (padding >= 0) "Source archive leaves no room for the empty gzip member"
  copyFile archive target
  withBinaryFile target AppendMode $ \output -> do
    -- A valid empty gzip member. FCOMMENT lets padding increase only the compressed size.
    BS.hPut output (BS.pack [31,139,8,16,0,0,0,0,0,255])
    LBS.hPut output (LBS.replicate (fromInteger padding) 97)
    BS.hPut output (BS.pack [0,3,0,0,0,0,0,0,0,0,0])
  actual <- getFileSize target
  require (actual == compressedLimit) "Incorrect exact-limit fixture size"

feedFifo :: FilePath -> CreateProcess -> FilePath -> FilePath -> IO (Run, BS.ByteString)
feedFifo work command fifo boundary = do
  createNamedPipe fifo 0o600
  -- The read/write keeper prevents early EOF and retains unread bytes after the reviewer exits.
  let withFifoHandle mode = bracket
        (do fd <- openFd fifo mode defaultFileFlags {cloexec = True}
            fdToHandle fd `onException` closeFd fd)
        hClose
  withFifoHandle ReadWrite $ \keeper ->
    bounded "feeding and reviewing FIFO" $ do
      let feed = withFifoHandle WriteOnly $ \writer -> do
            hSetBuffering writer NoBuffering
            withBinaryFile boundary ReadMode $ \input ->
              let pump = do
                    chunk <- BS.hGetSome input 4096
                    unless (BS.null chunk) (BS.hPut writer chunk >> pump)
              in pump
            BS.hPut writer oversizedTail
      (_, result) <- concurrently feed (runCommand work command)
      unread <- BS.hGetNonBlocking keeper (BS.length oversizedTail)
      pure (result, unread)

measureRegular :: FilePath -> CreateProcess -> [(String, String)] -> FilePath -> FilePath -> IO (Run, Integer, Integer)
measureRegular work command environment source probe = do
  let variables = [("LD_PRELOAD", probe), ("MEASURE_READ_PATH", source)]
  result@(_, _, err) <- bounded "measuring regular archive reads" $
    runCommand work command {env = Just (withVariables variables environment)}
  let measurement prefix = case mapMaybe (stripPrefix prefix) (lines err) of
        [value] -> readMaybe value
        _ -> Nothing
  case (measurement "Source read bytes: ", measurement "Unread source bytes at close: ") of
    (Just consumed, Just unread) | consumed >= 0 && unread >= 0 -> pure (result, consumed, unread)
    _ -> die ("Missing or ambiguous source measurements: " ++ err)

report :: String -> Integer -> Integer -> Bool -> IO Bool
report description consumed unread ok = do
  putStrLn (description ++ "; read " ++ show consumed ++ " bytes, left " ++ show unread ++
    " unread; " ++ if ok then "PASS" else "MISMATCH")
  pure ok

runChecks :: Inputs -> FilePath -> IO ()
runChecks inputs work = do
  let boundary = work </> "boundary.gz"
      oversized = work </> "oversized.gz"
      inventory = work </> "files.txt"
      probe = work </> "archive-io-count.so"
  atLimit (sourceArchive inputs) boundary
  copyFile boundary oversized
  BS.appendFile oversized oversizedTail
  boundaryDigest <- digest work boundary
  oversizedDigest <- digest work oversized
  cSource <- getDataFileName "cbits/archive-io-count.c"
  _ <- commandSucceeded work "building archive read probe" $
    proc "cc" ["-Wall", "-Wextra", "-Werror", "-fPIC", "-shared", cSource, "-o", probe, "-ldl"]
  contents <- withFile (inventoryPath inputs) ReadMode $ \input -> do
    hSetEncoding input utf8
    hGetContents' input
  let files = map (\path -> fromMaybe path (stripPrefix "./" path)) (lines contents)
  require (not (null files)) "Source inventory is empty"
  withFile inventory WriteMode $ \output -> do
    hSetEncoding output utf8
    hPutStr output (unlines files)
  environment <- withVariables [("TMPDIR", work)] <$> getEnvironment
  let command mode source checksum stage =
        let args = case mode of
              Direct -> ["--check-source", sourceRoot inputs, archiveTop inputs, inventory, source, stage]
              PrivateCopy -> [source, checksum, stage]
        in (proc (reviewer inputs) args) {cwd = Just (sourceRoot inputs), env = Just environment}
      noPrivateCopy = do
        leftovers <- filter ("edgar-review." `isPrefixOf`) <$> listDirectory work
        require (null leftovers) "Private review directory leaked"
      refused description diagnostic stage (status, _, err) = do
        exists <- doesPathExist stage
        require (status /= ExitSuccess && diagnostic `isInfixOf` err && not exists) $
          description ++ ": incorrect refusal: " ++ err
        noPrivateCopy
  checks <- forM [Direct, PrivateCopy] $ \mode -> do
    let name = label mode
        stage suffix = work </> (name ++ suffix)
        review = command mode
        oversizedDiagnostic = "Oversized compressed archive"
        measure source checksum target =
          measureRegular work (review source checksum target) environment source probe

    let accepted = stage "-accepted"
    ((status, _, err), consumed, unread) <- measure boundary boundaryDigest accepted
    require (status == ExitSuccess) (name ++ ": exact-limit archive refused: " ++ err)
    forM_ files $ \file -> do
      original <- BS.readFile (sourceRoot inputs </> file)
      staged <- BS.readFile (accepted </> archiveTop inputs </> file)
      require (original == staged) (name ++ ": staged source bytes differ: " ++ file)
    noPrivateCopy
    exact <- report (name ++ " regular exact: staged byte-identical contents")
      consumed unread (consumed == compressedLimit && unread == 0)

    let rejected = stage "-regular-refused"
    (regularResult, regularBytes, regularUnread) <- measure oversized oversizedDigest rejected
    refused (name ++ " regular oversized") oversizedDiagnostic rejected regularResult
    let tailSize = fromIntegral (BS.length oversizedTail)
    regular <- report (name ++ " regular oversized: refused") regularBytes regularUnread
      (regularBytes <= compressedLimit + 1 && regularUnread >= tailSize - 1)

    let fifo = stage ".fifo"
        fifoStage = stage "-refused"
    (fifoResult, rest) <- feedFifo work (review fifo oversizedDigest fifoStage) fifo boundary
    refused (name ++ " FIFO oversized") oversizedDiagnostic fifoStage fifoResult
    let fifoUnread = fromIntegral (BS.length rest)
    streamed <- report (name ++ " FIFO oversized: refused") (compressedLimit + tailSize - fifoUnread)
      fifoUnread (rest == BS.drop 1 oversizedTail)

    let existing = stage "-existing"
        sentinel = existing </> "keep"
    createDirectory existing
    BS.writeFile sentinel (BSC.pack "keep")
    (existingStatus, _, existingErr) <- bounded (name ++ " existing destination") $
      runCommand work (review boundary boundaryDigest existing)
    marker <- BS.readFile sentinel
    require (existingStatus /= ExitSuccess && "already exists" `isInfixOf` existingErr &&
             marker == BSC.pack "keep") (name ++ ": existing destination: " ++ existingErr)
    noPrivateCopy
    pure [exact, regular, streamed]

  let wrongDigest = work </> "wrong-digest"
  digestResult <- bounded "bad digest" $
    runCommand work (command PrivateCopy boundary (replicate 64 '0') wrongDigest)
  refused "wrong digest" "does not match the recorded digest" wrongDigest digestResult
  let mismatches = length (filter not (concat checks))
  putStrLn ("9 cases completed, " ++ show mismatches ++ " I/O budget mismatches")
  require (mismatches == 0) "Archive input consumption differs from the expected budget"

main :: IO ()
main = do
  args <- getArgs
  case args of
    [review, root, top, inventory, archive] -> do
      inputs <- Inputs <$> canonicalizePath review <*> canonicalizePath root <*> pure top
                       <*> canonicalizePath inventory <*> canonicalizePath archive
      withSystemTempDirectory "archive-read-check" (runChecks inputs)
    _ -> die "Usage: check-archive-reads REVIEW ROOT TOP INVENTORY ARCHIVE"
