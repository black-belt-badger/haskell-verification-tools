{-# LANGUAGE ForeignFunctionInterface #-}
{-# LANGUAGE TypeApplications #-}
import qualified Data.ByteString as B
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
  timed "interactive callback failure followed by a blocked final flush" $
    withChild 500000 (proc "./hold" []) $ \p -> do
      let h = childInput p
      n <- read <$> hGetLine (childOutput p)
      B.hPut h (B.replicate n 65)
      hSetBuffering h (BlockBuffering (Just 1024))
      hPutStr h (replicate 10 'A')
      putStrLn "callback raising ORIGINAL"
      fail "ORIGINAL" :: IO ()
