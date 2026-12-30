{-# LANGUAGE ForeignFunctionInterface #-}
{-# LANGUAGE TypeApplications #-}
import Control.Concurrent
import Control.Exception
import Control.Monad
import Foreign.C.Types
import GHC.Clock
import System.Directory
import System.IO
import System.Posix.Process
import System.Process
import System.Timeout
import Verification.Quint.Process
import Verification.Process.Interactive

foreign import ccall unsafe "observed" observed :: IO CInt

timed msg op = do
  putStrLn ("-- " ++ msg)
  t <- getMonotonicTimeNSec
  x <- try @SomeException op
  s <- getMonotonicTimeNSec
  print (x, (s-t) `div` 1000000, "ms")

main = do
  hSetBuffering stdout NoBuffering
  let run args = runLogged "." Nothing 1 "/bin/sh" ["-c",args]
  timed "ordinary nonzero command" (run "echo ORIGINAL >&2; exit 17")
  timed "internal timeout at 1s" (run "echo TIMEOUT >&2; exec /bin/sleep 1.7")
  timed "external timeout at 0.1s" (timeout 100000 (run "exec /bin/sleep 0.6"))
  timed "outer timeout at 1.2s during failed cleanup" (timeout 1200000 (run "exec /bin/sleep 1.7"))
  pid <- observed
  threadDelay 800000
  let file = "/proc/" ++ show pid ++ "/stat"
  found <- doesFileExist file
  when found $ do
    readFile file >>= print . take 4 . words
    getProcessStatus False False (fromIntegral pid) >>= print
  timed "interactive callback failure" (withChild 1000000 (proc "/bin/sleep" ["0.3"]) (\_ -> fail "ORIGINAL" :: IO ()))
