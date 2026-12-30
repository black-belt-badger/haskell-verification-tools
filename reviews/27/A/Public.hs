{-# LANGUAGE TypeApplications #-}
import Verification.Quint
import System.Directory
import System.Timeout
import System.Environment
import Control.Exception
import Control.Monad
import System.FilePath

main = do
  let check = runCheck' where runCheck' m = runCheck m (Check "init" "step" [] [])
  setEnv "FIXTURE" "fifo"
  withCompiledModel "Example.qnt" $ \m -> do
    r <- timeout 600000 (check m)
    print ("TLC with named pipe trace, 600ms outer timeout", r)
    setEnv "FIXTURE" "loop"
    check m >>= print
    setEnv "FIXTURE" "directory"
    check m >>= print
  setEnv "FIXTURE" "unreadable"
  let leftovers = listDirectory "temp" >>= print
  typecheckModel "Example.qnt" >>= print
  leftovers
  withCompiledModel "Example.qnt" $ \_ -> pure ()
  leftovers
  x <- try @SomeException $ withCompiledModel "Example.qnt" $ \_ -> fail "ORIGINAL" :: IO (Either SomeException ())
  print x
  leftovers
