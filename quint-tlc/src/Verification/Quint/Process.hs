{-# LANGUAGE CApiFFI #-}
{-# LANGUAGE TypeApplications #-}
module Verification.Quint.Process (runLogged, runLoggedIn, requireSuccess) where

import Control.Concurrent (forkFinally, newEmptyMVar, putMVar, takeMVar, threadWaitRead)
import Control.Exception (SomeException, bracket, mask, throwIO, try)
import Control.Monad (unless)
import qualified Data.ByteString.Char8 as BS
import Foreign.C.Error (throwErrnoIfMinus1)
import Foreign.C.String (peekCString, withCString)
import Foreign.C.Types (CInt(..), CUInt(..))
import System.Exit (ExitCode(..))
import System.IO (hClose)
import System.IO.Error (catchIOError, isDoesNotExistError)
import System.IO.Temp (withTempFile)
import System.Posix.IO (closeFd)
import System.Posix.Signals (sigKILL, signalProcessGroup)
import System.Posix.Types (CPid(..), Fd(..))
import System.Process
import System.Timeout (timeout)

-- A single file preserves interleaved diagnostics without pipe backpressure.
-- Each invocation owns its process group, including Quint's Java subprocess.
runLogged :: FilePath -> Maybe [(String, String)] -> Int -> FilePath -> [String]
          -> IO (ExitCode, BS.ByteString)
runLogged work = runLoggedIn work (Just work)

-- A relative model path must retain its meaning without putting logs
-- or generated files in the caller's source directory.
runLoggedIn :: FilePath -> Maybe FilePath -> Maybe [(String, String)] -> Int -> FilePath -> [String]
            -> IO (ExitCode, BS.ByteString)
runLoggedIn work directory environment seconds command args =
  withTempFile work "command.log" $ \path output -> do
    -- process encodes argv with the foreign encoding. Under LC_ALL=C this
    -- can silently drop characters and select a different existing model.
    mapM_ checkArgument (command : args)
    let spec = (proc command args)
          { cwd = directory, env = environment, std_in = NoStream
          , std_out = UseHandle output, std_err = UseHandle output
          , create_group = True }
    status <- mask $ \restore -> do
      (_, _, _, child) <- createProcess spec
      pid <- getPid child
      let watch = maybe (fail "missing Quint child PID") watchLeader pid
          stop group = signalProcessGroup sigKILL group `catchIOError` \err ->
            unless (isDoesNotExistError err) (ioError err)
      outcome <- try @SomeException (restore (timeout (seconds * 1000000) watch))
      -- No waitForProcess before the final group signal, even on normal exit.
      stopped <- try @SomeException (mapM_ stop pid)
      code <- reap child
      either throwIO pure stopped
      finished <- either throwIO pure outcome
      pure (code <$ finished)
    hClose output
    logBytes <- BS.readFile path
    case status of
      Just code -> pure (code, logBytes)
      Nothing -> ioError . userError $
        unwords (command : args) ++ " timed out after " ++ show seconds ++ "s\n" ++ BS.unpack logBytes
  where
    checkArgument arg = do
      actual <- withCString arg peekCString
      unless (actual == arg) $ fail "Lossy process argument encoding. Use UTF-8 and avoid NUL."

-- Linux pidfd readiness observes exit without reaping the leader. Its ID
-- stays reserved while we stop descendants that may still hold the log.
watchLeader :: CPid -> IO ()
watchLeader pid = bracket open closeFd threadWaitRead
  where open = Fd <$> throwErrnoIfMinus1 "pidfd_open" (pidfdOpen pid 0)

foreign import capi unsafe "sys/pidfd.h pidfd_open"
  pidfdOpen :: CPid -> CUInt -> IO CInt

-- Called while masked, after the final signal attempt. The worker is the
-- sole waiter. Only the caller's wait on its result can be interrupted or
-- expire, so cancellation cannot abandon a child that exits later.
reap :: ProcessHandle -> IO ExitCode
reap child = do
  result <- newEmptyMVar
  _ <- forkFinally (waitForProcess child) (putMVar result)
  status <- timeout 2000000 (takeMVar result)
  case status of
    Nothing -> fail "Quint child still awaiting reap after 2 seconds"
    Just outcome -> either throwIO pure outcome

requireSuccess :: FilePath -> Maybe [(String, String)] -> Int -> FilePath -> [String] -> IO BS.ByteString
requireSuccess work environment seconds command args = do
  (code, output) <- runLogged work environment seconds command args
  unless (code == ExitSuccess) . ioError . userError $
    unwords (command : args) ++ " failed (" ++ show code ++ ")\n" ++ BS.unpack output
  pure output
