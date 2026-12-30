{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE TypeApplications #-}
module Main where

import Control.Concurrent (newEmptyMVar, putMVar, takeMVar, threadDelay, yield)
import Control.Concurrent.Async
import Control.Exception
import Control.Monad (unless, void, when)
import qualified Data.ByteString.Char8 as B
import Foreign.C.Types (CInt(..))
import GHC.Clock (getMonotonicTimeNSec)
import System.Directory (doesDirectoryExist)
import System.Environment (getArgs, getExecutablePath)
import System.Exit (ExitCode(..), exitWith)
import System.IO
import System.IO.Error (isDoesNotExistError, isResourceVanishedError)
import System.Posix.Process (getParentProcessID, getProcessID)
import System.Posix.Types (CPid(..))
import System.Process
import System.Timeout (timeout)
import Verification.Process.Interactive

main :: IO ()
main = do
  args <- getArgs
  exe <- getExecutablePath
  mapM_ (\h -> hSetBuffering h NoBuffering) [stdout, stderr]
  case args of
    [] -> tests (\mode -> proc exe [mode])
    ["flood"] -> do
      concurrently_ (B.hPut stdout payload) (B.hPut stderr diagnostics)
      B.hGetContents stdin >>= equal "request" payload
      B.hPut stderr "last diagnostic\n"
      exitWith (ExitFailure 17)
    ["pause"] -> withAsync (B.hPut stdout payload) $ \writer -> do
      B.hGetLine stdin >>= equal "pause" "paused"
      poll writer >>= check "writer should be blocked" . maybe True (const False)
      B.hPutStrLn stderr "pending"
      wait writer
      B.hPutStrLn stderr "done"
    ["closed"] -> do
      B.hGetLine stdin >>= equal "start" "start"
      result <- try (B.hPut stdout "message")
      check "broken pipe" (either isResourceVanishedError (const False) result)
      B.hPut stderr "reader closed\n"
      exitWith (ExitFailure 23)
    ["no-reader"] -> hClose stdin >> B.hPutStrLn stderr "closed" >> block
    ["full-pipe"] -> do
      pid <- getProcessID
      capacity <- inputCapacity
      putStrLn (show pid ++ " " ++ show capacity)
      threadDelay 6500000
    ["reject"] -> do
      hClose stdin
      B.hPutStrLn stderr "closed"
      B.hPut stderr diagnostics
      B.hPutStrLn stderr "rejected"
      exitWith (ExitFailure 42)
    ["tree"] -> do
      _ <- createProcess (proc exe ["leaf"]) { std_in = NoStream }
      B.hGetLine stdin >>= equal "finish" "exit"
    ["leaf"] -> do
      parent <- getParentProcessID
      pid <- getProcessID
      putStrLn (show parent ++ " " ++ show pid)
      block
    ["block"] -> block
    ["eof"] -> B.hGetContents stdin >>= B.hPut stdout
    _ -> fail "unknown test mode"

block :: IO ()
block = bracket createPipe (\(r, w) -> hClose r >> hClose w) $ \(r, _) -> void (B.hGetLine r)

payload, diagnostics :: B.ByteString
payload = B.replicate (2 * 1024 * 1024) '\255'
diagnostics = B.replicate (B.length payload) '\0'

check :: String -> Bool -> IO ()
check label ok = unless ok (fail label)

equal :: Eq a => String -> a -> a -> IO ()
equal label expected actual = check label (expected == actual)

closed :: Pipes -> IO ()
closed pipes = mapM_ (\h -> hIsClosed h >>= check "leaked handle")
  [childInput pipes, childOutput pipes, childError pipes]

data Original = Original deriving (Show, Eq)
instance Exception Original

foreign import ccall unsafe "input_capacity" inputCapacity :: IO CInt
foreign import ccall unsafe "deny_stop" denyStop :: CInt -> CPid -> IO ()
foreign import ccall unsafe "peer_state" peerState :: CPid -> IO CInt

-- #27 used two equal-lived peers to isolate a blocked stdin flush from
-- the five-second wait for exit. Neither peer reads any input.
fullPipe :: CreateProcess -> Bool -> Bool -> IO ()
fullPipe peer deny buffered = do
  ready <- newEmptyMVar
  let slot = if buffered then 1 else 0
      label = "full pipe, denied=" ++ show deny ++ ", buffered=" ++ show buffered
      run = withChild 3000000 peer $ \p -> do
        [pidText, sizeText] <- words <$> hGetLine (childOutput p)
        let pid = read pidText
            capacity = read sizeText
            input = childInput p
        check "pipe capacity" (capacity > 0)
        B.hPut input (B.replicate capacity 'A')
        when buffered $ do
          hSetBuffering input (BlockBuffering (Just 1024))
          hPutStr input (replicate 10 'A')
        when deny (denyStop slot pid)
        start <- getMonotonicTimeNSec
        putMVar ready (pid, p, start)
        throwIO Original :: IO ()
      awaitReap pid = do
        state <- peerState pid
        unless (state == -1) (threadDelay 20000 >> awaitReap pid)
      timedRun = do
        outcome <- try @Original run
        end <- getMonotonicTimeNSec
        pure (outcome, end)
      observe worker = do
        (pid, p, start) <- takeMVar ready
        threadDelay 500000
        readers <- mapM hIsClosed [childOutput p, childError p]
        (outcome, end) <- wait worker
        let elapsed = (end - start) `div` 1000000
        state <- peerState pid
        B.putStrLn $ B.pack (label ++ ", readers closed at 500ms=" ++ show readers ++
                            ", returned in " ++ show elapsed ++ "ms, peer state=" ++ show state)
        equal "original callback exception" (Left Original) outcome
        awaitReap pid
        closed p
        equal "prompt output cleanup" [True,True] readers
        equal "peer state at return" (if deny then 0 else -1) state
        check "bounded cleanup" (elapsed < 6000)
  let probe = withAsync timedRun observe `finally` denyStop slot 0
  timeout 10000000 probe >>= equal (label ++ " timed out") (Just ())

tests :: (String -> CreateProcess) -> IO ()
tests child = do
  let run mode = withChild 10000000 (child mode)
  putStrLn "concurrent binary stdout, stderr and stdin, final diagnostic, nonzero status"
  (code, (pipes, streams)) <- run "flood" $ \p -> do
    captured <- communicate p payload
    pure (p, captured)
  equal "flood exit" (ExitFailure 17) code
  equal "separate exact streams" (payload, diagnostics <> "last diagnostic\n") streams
  closed pipes

  putStrLn "signal exit preserves the last unterminated diagnostic"
  let signalled = proc "/bin/sh" ["-c", "printf fatal >&2; kill -TERM $$"]
  fatal <- withChild 5000000 signalled (\p -> communicate p "")
  equal "terminated" (ExitFailure (-15), ("", "fatal")) fatal

  putStrLn "pause a reader after one byte and resume on a separate event"
  result <- run "pause" $ \p -> do
    B.hGet (childOutput p) 1 >>= equal "first byte" (B.take 1 payload)
    B.hPutStrLn (childInput p) "paused"
    B.hGetLine (childError p) >>= equal "pending marker" "pending"
    communicate p ""
  equal "resumed" (ExitSuccess, (B.tail payload, "done\n")) result

  putStrLn "preclosed stdout, stderr remains readable"
  broken <- run "closed" $ \p -> do
    hClose (childOutput p)
    B.hPutStrLn (childInput p) "start"
    B.hGetContents (childError p)
  equal "preclosed" (ExitFailure 23, "reader closed\n") broken

  putStrLn "child rejects input before reading, final diagnostics survive"
  rejected <- run "reject" $ \p -> do
    B.hGetLine (childError p) >>= equal "stdin closed" "closed"
    communicate p payload
  equal "early exit" (ExitFailure 42, ("", diagnostics <> "rejected\n")) rejected
  localError <- try @IOException $ run "block" $ \p -> do
    hClose (childInput p)
    communicate p "request"
  check "local write failures still propagate" (either (const True) (const False) localError)

  putStrLn "EOF on return and handles closed even without communicate"
  (eofCode, eofPipes) <- run "eof" pure
  equal "EOF" ExitSuccess eofCode
  closed eofPipes

  putStrLn "original exception survives a second failure flushing buffered input"
  let buffer p = do
        B.hGetLine (childError p) >>= equal "no reader" "closed"
        hSetBuffering (childInput p) (BlockBuffering (Just 1024))
        B.hPut (childInput p) "buffered"
  control <- try (run "no-reader" buffer)
  check "close really fails" (either isResourceVanishedError (const False) control)
  saved <- newEmptyMVar
  failed <- try @Original $ run "no-reader" $ \p -> do
    buffer p
    putMVar saved p
    throwIO Original
  equal "exception precedence" (Left Original) (failed :: Either Original (ExitCode, ()))
  takeMVar saved >>= closed

  fullPipe (child "full-pipe") False True
  concurrently_ (fullPipe (child "full-pipe") True False)
                (fullPipe (child "full-pipe") True True)
  putStrLn "PASS full-pipe cleanup, original exception and eventual reap"

  putStrLn "launch failure, invalid deadline, blocked read, blocked write and exit timeout"
  launch <- try $ withChild 1000000 (proc "/nonexistent-interactive-process/missing" []) (const (pure ()))
  check "launch error" (either isDoesNotExistError (const False) launch)
  invalid <- try @IOException $ withChild 0 (child "block") (const (pure ()))
  check "invalid deadline" (either (const True) (const False) invalid)
  let deadline action = do
        outcome <- try @ChildTimeout $ withChild 200000 (child "block") action
        equal "deadline" (Left (ChildTimeout 200000)) outcome
  deadline (void . B.hGetLine . childOutput)
  deadline (\p -> void (communicate p payload))
  deadline (const (pure ()))

  putStrLn "time out during live descendant I/O"
  -- The finalizer can't reach EOF until the group is stopped. An independent
  -- limit turns a reversed cleanup order into a test failure instead of a hang.
  drained <- newEmptyMVar
  let interactTree ready p = do
        ids <- B.hGetLine (childOutput p)
        let drain = timeout 2000000 (B.hGetContents (childError p)) >>= putMVar drained
        finally (putMVar ready (p, ids) >> block) drain
      checkDrain = timeout 1000000 (takeMVar drained) >>= equal "cleanup EOF" (Just (Just ""))
  started <- newEmptyMVar
  expired <- try $ withChild 2000000 (child "tree") (interactTree started)
  equal "tree timed out" (Left (ChildTimeout 2000000)) expired
  checkDrain
  Just (timedPipes, timedIds) <- timeout 1000000 (takeMVar started)
  closed timedPipes
  gone timedIds

  putStrLn "cancel during live descendant I/O and reap the leader"
  ready <- newEmptyMVar
  withAsync (run "tree" (interactTree ready)) $ \worker -> do
    Just (p, ids) <- timeout 10000000 (takeMVar ready)
    cancel worker
    outcome <- waitCatch worker
    equal "cancellation" (Just AsyncCancelled) (either fromException (const Nothing) outcome)
    checkDrain
    closed p
    gone ids

  putStrLn "leader exits while descendant holds both output pipes"
  (treeCode, (ids, tailBytes)) <- run "tree" $ \p -> do
    ids <- B.hGetLine (childOutput p)
    rest <- communicate p "exit\n"
    pure (ids, rest)
  equal "leader exit" ExitSuccess treeCode
  equal "no stray output" ("", "") tailBytes
  gone ids

-- Only the direct child is ours to reap. An orphan may briefly be a zombie
-- before init reaps it. Wait for disappearance or death, never a fixed delay.
gone :: B.ByteString -> IO ()
gone line = do
  [parent, leaf] <- pure (map (read . B.unpack) (B.words line) :: [Int])
  let path pid = "/proc/" ++ show pid
      dead = do
        stat <- try (B.readFile (path leaf ++ "/stat"))
        case stat of
          Left err | isDoesNotExistError err -> pure ()
                   | otherwise -> throwIO err
          Right bytes | ") Z " `B.isInfixOf` bytes -> pure ()
                      | otherwise -> yield >> dead
  doesDirectoryExist (path parent) >>= check "leader not reaped" . not
  timeout 2000000 dead >>= equal "descendant survived" (Just ())
