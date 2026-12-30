{-# LANGUAGE TypeApplications #-}
import qualified Data.ByteString as B
import Control.Concurrent
import Control.Concurrent.Async
import Control.Exception
import Control.Monad
import GHC.Clock
import System.Directory
import System.Environment
import System.IO
import System.Process
import System.Posix.Process
import Verification.Quint.Process
import Verification.Process.Interactive

challenge buffered = do
  ready <- newEmptyMVar
  let op = withChild 2000000 (proc "./short-peer" []) $ \p -> do
        [pid,n] <- map read . words <$> hGetLine (childOutput p)
        let h = childInput p
        B.hPut h (B.replicate n 65)
        when buffered $ do
          hSetBuffering h (BlockBuffering (Just 1024))
          hPutStr h (replicate 10 'A')
        now <- getMonotonicTimeNSec
        putMVar ready (pid,p,now)
        fail "ORIGINAL" :: IO ()
  withAsync (try @SomeException op) $ \child -> do
    (pid,p,now) <- takeMVar ready
    threadDelay 500000
    cs <- mapM hIsClosed [childOutput p, childError p]
    live <- doesDirectoryExist ("/proc/" ++ show pid)
    x <- wait child
    end <- getMonotonicTimeNSec
    alive <- doesDirectoryExist ("/proc/" ++ show pid)
    pure (pid, buffered, cs, live, x, (end-now) `div` 1000000, alive)
main = do
  hSetBuffering stdout NoBuffering
  putStrLn "Quint healthy group signal, internal timeout"
  try @SomeException (runLogged "." Nothing 1 "/bin/sh" ["-c","echo MARKER >&2; exec sleep 1.6"]) >>= print
  putStrLn "interactive healthy group signal, full buffered pipe"
  challenge True >>= print
  setEnv "FAIL_SIGNAL_TEST" "yes"
  putStrLn "Quint injected EPERM, internal timeout"
  try @SomeException (runLogged "." Nothing 1 "/bin/sh" ["-c","echo MARKER >&2; exec sleep 1.6"]) >>= print
  putStrLn "interactive EPERM, two equally long-lived peers and full pipes"
  (without,with) <- concurrently (challenge False) (challenge True)
  print without
  print with
  threadDelay 400000
  forM_ [without,with] $ \(pid,_,_,_,_,_,_) -> do
    stillThere <- doesDirectoryExist ("/proc/" ++ show pid)
    print (pid, "still in proc", stillThere)
