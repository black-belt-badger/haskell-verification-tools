{-# LANGUAGE CApiFFI #-}
{-# LANGUAGE TypeApplications #-}
module Verification.Process.Interactive
  ( Pipes, childInput, childOutput, childError
  , ChildTimeout(..), withChild, communicate
  ) where

import Control.Concurrent (rtsSupportsBoundThreads, threadWaitRead)
import Control.Concurrent.Async (async, concurrently, waitBoth, waitCatch, withAsync)
import Control.Exception
import Control.Monad (unless, void, when)
import qualified Data.ByteString as BS
import Foreign.C.Error (throwErrnoIfMinus1)
import Foreign.C.Types (CInt(..), CUInt(..))
import System.Exit (ExitCode)
import System.IO
import System.IO.Error (catchIOError, isDoesNotExistError, isResourceVanishedError)
import System.Posix.IO (closeFd)
import System.Posix.Signals (sigKILL, signalProcessGroup)
import System.Posix.Types (CPid(..), Fd(..))
import System.Process
import System.Timeout (timeout)

-- | Binary handles valid only within 'withChild'. Input is unbuffered.
data Pipes = Pipes
  { childInput :: Handle
  , childOutput :: Handle
  , childError :: Handle
  }

-- | The interaction or the child's exit exceeded the given microseconds.
newtype ChildTimeout = ChildTimeout Int deriving (Eq, Show)
instance Exception ChildTimeout

-- | Run an interruptible interaction and wait for exit under one deadline.
-- Overrides the three streams and process-group settings. A nonzero exit is
-- data. Launch and interaction exceptions propagate after cleanup.
withChild :: Int -> CreateProcess -> (Pipes -> IO a) -> IO (ExitCode, a)
withChild micros spec interactWith = do
  when (micros <= 0) $ fail "withChild requires a positive deadline"
  unless rtsSupportsBoundThreads $ fail "withChild requires -threaded"
  mask $ \restore -> do
    (Just input, Just output, Just err, child) <- createProcess spec
      { std_in = CreatePipe, std_out = CreatePipe, std_err = CreatePipe
      , create_group = True, new_session = False, delegate_ctlc = False
      , close_fds = True }
    -- Only this scope can reap the freshly created process.
    Just pid <- getPid child
    let handles = [input, output, err]
        run = do
          mapM_ (\h -> hSetBinaryMode h True) handles
          hSetBuffering input NoBuffering
          interactWith (Pipes input output err) <* hClose input
        -- A callback finalizer can be waiting for EOF. Stop the group before
        -- withAsync cancels and joins the workers, even on external cancellation.
        stop = void (try @SomeException (killGroup pid))
    result <- try @SomeException $
      withAsync (restore (watchLeader pid)) $ \leader ->
        withAsync (restore run) $ \worker ->
          flip onException stop $ do
            timed <- restore (timeout micros (waitBoth leader worker))
            maybe (throwIO (ChildTimeout micros)) (pure . snd) timed
    -- Never signal a recycled group ID. Reap only after the last signal.
    cleanup <- try @SomeException $ do
      stopped <- try @SomeException (killGroup pid)
      reaper <- async (waitForProcess child)
      readers <- mapM (try @SomeException . hClose) [output, err]
      -- Success already closed stdin. On failure a callback may have left
      -- buffered bytes behind a full pipe. If the stop failed, flushing can
      -- take as long as the peer lives. Bound only our wait on both workers.
      closer <- case result of
        Right _ -> pure Nothing
        Left _ -> Just <$> async (hClose input)
      status <- timeout 5000000 (mapM_ waitCatch closer >> waitCatch reaper)
      mapM_ (either throwIO pure) (stopped : readers)
      maybe (fail "withChild could not reap the child within 5 seconds") (either throwIO pure) status
    value <- either throwIO pure result
    code <- either throwIO pure cleanup
    pure (code, value)

-- Observe exit without reaping. A descendant may still hold the write ends
-- open, so terminate the group before waiting for the caller's EOF reads.
watchLeader :: CPid -> IO ()
watchLeader pid = do
  let open = Fd <$> throwErrnoIfMinus1 "pidfd_open" (pidfdOpen pid 0)
  bracket open closeFd threadWaitRead
  killGroup pid

foreign import capi unsafe "sys/pidfd.h pidfd_open"
  pidfdOpen :: CPid -> CUInt -> IO CInt

killGroup :: CPid -> IO ()
killGroup pid = signalProcessGroup sigKILL pid `catchIOError` \err ->
  unless (isDoesNotExistError err) (ioError err)

-- | Write a final request, close stdin and strictly collect both remaining
-- streams concurrently. A peer may close stdin early to reject a request.
-- Keep draining in that case. Use direct writes if delivery errors matter.
-- For large or untrusted output use streaming reads.
communicate :: Pipes -> BS.ByteString -> IO (BS.ByteString, BS.ByteString)
communicate pipes request = snd <$> concurrently send collect
  where
    send = do
      unless (BS.null request) $ allowBrokenPipe (BS.hPut (childInput pipes) request)
      allowBrokenPipe (hClose (childInput pipes))
    allowBrokenPipe action = catchIOError action $ \err ->
      unless (isResourceVanishedError err) (ioError err)
    collect = concurrently (BS.hGetContents (childOutput pipes))
                           (BS.hGetContents (childError pipes))
