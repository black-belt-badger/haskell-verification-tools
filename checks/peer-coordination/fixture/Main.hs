{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE TypeApplications #-}

module Main (main) where

import Control.Concurrent (newEmptyMVar, putMVar, takeMVar, tryTakeMVar)
import Control.Concurrent.Async (AsyncCancelled, cancel, waitCatch, withAsync)
import Control.Exception (fromException, try)
import Control.Monad (unless)
import qualified Data.ByteString.Char8 as B
import System.Directory (doesDirectoryExist)
import System.Environment (getArgs, getExecutablePath)
import System.Exit (ExitCode(..), exitWith)
import System.IO (BufferMode(NoBuffering), Handle, hIsClosed, hSetBuffering, stdin, stderr, stdout)
import System.Posix.Process (getProcessID)
import System.Process (CreateProcess, proc)
import Verification.Process.Interactive (ChildTimeout(..), Pipes, childError, childInput, childOutput, communicate, withChild)

data Owned = Owned String Pipes

main :: IO ()
main = do
  hSetBuffering stdout NoBuffering
  hSetBuffering stderr NoBuffering
  args <- getArgs
  self <- getExecutablePath
  case args of
    [] -> checks self
    ["peer"] -> peer False
    ["waiting-peer"] -> peer True
    ["setup-failed"] -> B.hPutStrLn stdout "SETUP FAILED" >> exitWith (ExitFailure 7)
    ["contracts"] -> do
      announce "CONTRACTS"
      expect "QUERY" stdin
      B.hPutStrLn stdout "RESULT ok"
      expect "DONE" stdin
      B.hPutStrLn stderr "contracts complete"
    _ -> fail "Unknown fixture role"

peer :: Bool -> IO ()
peer waiting = do
  announce "READY"
  B.hPutStrLn stdout "RUN QUERY"
  expect "RESULT ok" stdin
  if waiting
    then B.hPutStrLn stdout "WAITING" >> expect "UNLOCK" stdin
    else B.hPutStrLn stdout "OBSERVED 1"
  expect "DONE" stdin
  B.hPutStrLn stderr "peer complete"

announce :: B.ByteString -> IO ()
announce label = getProcessID >>= B.hPutStrLn stdout . B.unwords . (label :) . pure . B.pack . show

expect :: B.ByteString -> Handle -> IO ()
expect expected stream = do
  actual <- B.hGetLine stream
  unless (actual == expected) (fail ("Expected " ++ show expected ++ ", got " ++ show actual))

owner :: B.ByteString -> B.ByteString -> Pipes -> IO Owned
owner label marker pipes = case B.words marker of
  [actual, pid] | actual == label && not (B.null pid) && B.all (`elem` ['0'..'9']) pid ->
    pure (Owned (B.unpack pid) pipes)
  _ -> fail ("Unexpected readiness marker: " ++ show marker)

-- Only the peer decides readiness and which command to request. The
-- supervisor owns both child scopes and forwards the exact result.
coordinate :: Int -> CreateProcess -> CreateProcess -> ([Owned] -> IO ()) -> IO (ExitCode, Bool)
coordinate budget peerSpec contractsSpec onWaiting = withChild budget peerSpec $ \observer -> do
  first <- B.hGetLine (childOutput observer)
  if first == "SETUP FAILED" then pure False else do
    observed <- owner "READY" first observer
    expect "RUN QUERY" (childOutput observer)
    (status, (out, diagnostics)) <- withChild 5000000 contractsSpec $ \contracts -> do
      marker <- B.hGetLine (childOutput contracts)
      tested <- owner "CONTRACTS" marker contracts
      B.hPutStrLn (childInput contracts) "QUERY"
      reply <- B.hGetLine (childOutput contracts)
      unless (reply == "RESULT ok") (fail ("Unexpected contract result " ++ show reply))
      B.hPutStrLn (childInput observer) reply
      confirmation <- B.hGetLine (childOutput observer)
      if confirmation == "WAITING"
        then onWaiting [observed, tested] >> expect "OBSERVED 1" (childOutput observer)
        else unless (confirmation == "OBSERVED 1") (fail "Expected an independent observation")
      communicate contracts "DONE\n"
    unless (status == ExitSuccess && B.null out && diagnostics == "contracts complete\n")
      (fail "Unexpected contracts exit or diagnostics")
    (tailOutput, peerDiagnostics) <- communicate observer "DONE\n"
    unless (B.null tailOutput && peerDiagnostics == "peer complete\n") (fail "Unexpected peer diagnostics")
    pure True

verifyClosed :: Owned -> IO ()
verifyClosed (Owned pid pipes) = do
  gone <- not <$> doesDirectoryExist ("/proc/" ++ pid)
  handlesClosed <- and <$> traverse hIsClosed [childInput pipes, childOutput pipes, childError pipes]
  unless (gone && handlesClosed) (fail "Expected a reaped leader and closed pipes")

checks :: FilePath -> IO ()
checks self = do
  let contracts = proc self ["contracts"]
      stopEarly = const (fail "Unexpected waiting peer")
      waiting = proc self ["waiting-peer"]
  result <- coordinate 5000000 (proc self ["peer"]) contracts stopEarly
  unless (result == (ExitSuccess, True)) (fail "Normal coordination failed")
  refused <- coordinate 5000000 (proc self ["setup-failed"]) (proc "/dev/null" []) stopEarly
  unless (refused == (ExitFailure 7, False)) (fail "A rejected peer setup must leave contracts unlaunched")
  putStrLn "PASS independent readiness, exact result handoff and setup failure without launch"
  cancelled <- newEmptyMVar
  withAsync (coordinate 5000000 waiting contracts (putMVar cancelled)) $ \worker -> do
    children <- takeMVar cancelled
    cancel worker
    resultOnCancel <- waitCatch worker
    unless (either (maybe False (const True) . fromException @AsyncCancelled) (const False) resultOnCancel)
      (fail "Expected cancellation to remain the outcome")
    mapM_ verifyClosed children
  timedOut <- newEmptyMVar
  timed <- try @ChildTimeout (coordinate 2000000 waiting contracts (putMVar timedOut))
  case timed of
    Left (ChildTimeout 2000000) -> do
      children <- tryTakeMVar timedOut >>= maybe (fail "Deadline expired before both children were ready") pure
      mapM_ verifyClosed children
    _ -> fail "Expected the outer deadline to reap both children"
  putStrLn "PASS external cancellation and outer timeout reap both children and close every pipe"
