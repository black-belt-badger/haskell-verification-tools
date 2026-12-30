{-# LANGUAGE CApiFFI #-}
{-# LANGUAGE TypeApplications #-}
module Verification.Quint.Process (runLogged, runLoggedIn, requireSuccess) where

import Control.Concurrent (forkFinally, newEmptyMVar, putMVar, takeMVar, threadWaitRead)
import Control.Exception (SomeException, annotateIO, bracket, displayException, mask,
                          onException, throwIO, try)
import Control.Exception.Annotation (ExceptionAnnotation(..))
import Control.Monad (unless)
import qualified Data.ByteString.Char8 as BS
import Foreign.C.Error (throwErrnoIfMinus1)
import Foreign.C.String (peekCString, withCString)
import Foreign.C.Types (CInt(..), CUInt(..))
import System.Exit (ExitCode(..))
import System.IO (hClose, hFileSize)
import System.IO.Error (catchIOError, isDoesNotExistError, tryIOError)
import System.IO.Temp (withTempFile)
import System.Posix.Files (getFileStatus)
import System.Posix.IO (OpenMode(ReadOnly), cloexec, closeFd, defaultFileFlags, fdToHandle, openFd)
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
runLoggedIn work directory environment seconds command args = do
  (outcome, reaped, bytes, problems) <- withTempFile work "command.log" $ \path output -> do
    -- process encodes argv with the foreign encoding. Under LC_ALL=C this
    -- can silently drop characters and select a different existing model.
    mapM_ checkArgument (command : args)
    let spec = (proc command args)
          { cwd = directory, env = environment, std_in = NoStream
          , std_out = UseHandle output, std_err = UseHandle output
          , create_group = True }
    mask $ \restore -> do
      -- Retain the original bytes even if the child unlinks its log. Use
      -- an independent offset so a late writer cannot move our cursor.
      fd <- openFd path ReadOnly defaultFileFlags { cloexec = True }
      (watched, stopped, code) <- (`onException` closeFd fd) $ do
        (_, _, _, child) <- createProcess spec
        pid <- getPid child
        let watch = maybe (fail "missing Quint child PID") watchLeader pid
            stop group = signalProcessGroup sigKILL group `catchIOError` \err ->
              unless (isDoesNotExistError err) (ioError err)
        watched <- try @SomeException (restore (timeout (seconds * 1000000) watch))
        -- No waitForProcess before the final group signal, even on normal exit.
        stopped <- tryIOError (mapM_ stop pid)
        code <- tryIOError (reap child)
        pure (watched, stopped, code)
      -- createProcess closed the parent's writer. Transfer ownership of
      -- the reader once, and snapshot only the bytes already written.
      logResult <- tryIOError $ bracket (fdToHandle fd `onException` closeFd fd) hClose $ \h ->
        restore $ hFileSize h >>= BS.hGet h . fromIntegral
      named <- tryIOError (getFileStatus path)
      let problem label = either (\err -> [label ++ " failed: " ++ displayException err]) (const [])
          errors = problem "group stop" stopped ++ problem "reap" code ++
                   problem "log path" named ++ problem "log read" logResult
      pure (watched, code, either (const BS.empty) id logResult, errors)
  let details = "\n" ++ unlines problems ++ BS.unpack bytes
      invocation = unwords (command : args)
      report status = fail (invocation ++ status ++ details)
  case outcome of
    -- Add context outside the temporary-file bracket. Preserve the
    -- original exception type and token for the caller's timeout handler.
    Left err -> annotateIO (CommandContext (invocation ++ details)) (throwIO err)
    Right Nothing -> report (" timed out after " ++ show seconds ++ "s")
    Right (Just ()) -> case reaped of
      Right code | null problems -> pure (code, bytes)
                 | otherwise -> report (" exited (" ++ show code ++ ")")
      Left _ -> report " exited with unknown status"
  where
    checkArgument arg = do
      actual <- withCString arg peekCString
      unless (actual == arg) $ fail "Lossy process argument encoding. Use UTF-8 and avoid NUL."

newtype CommandContext = CommandContext String

instance ExceptionAnnotation CommandContext where
  displayExceptionAnnotation (CommandContext message) = message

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
