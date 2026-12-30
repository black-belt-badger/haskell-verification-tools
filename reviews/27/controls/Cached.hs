module Main (main) where

import Control.Exception (IOException, displayException, finally, try)
import Control.Monad (unless, when)
import qualified Data.ByteString as B
import Data.List (isInfixOf)
import System.Directory (listDirectory)
import System.Environment (getArgs, getEnv)
import System.Exit (ExitCode(..))
import System.Posix.Files (setFileMode)
import Verification.Quint

main :: IO ()
main = do
  [mode] <- getArgs
  tmp <- getEnv "TMPDIR"
  let callback model = case mode of
        "healthy" -> do
          r <- runCheck model (Check "init" "step" ["belowTwo"] ["-workers","1","-seed","1","-fp","0"])
          unless (exitCode r == ExitFailure 12 && maybe False (not . B.null) (traceJSON r)) $
            fail "missing exit-12 witness"
        _ -> do
          setFileMode tmp 0o500
          when (mode == "lockfail") (fail "PRIMARY CALLBACK FAILURE")
  when (mode == "healthy") $ do
    typed <- typecheckModel "Beacon.qnt"
    putStrLn ("typed JSON bytes " ++ show (B.length (typedJSON typed)))
  result <- try (withCompiledModel "Beacon.qnt" callback) `finally` setFileMode tmp 0o700
  n <- length <$> listDirectory tmp
  print (mode, result :: Either IOException (), n)
  let expected = case (mode, result) of
        ("healthy", Right ()) -> n == 0
        ("lock", Right ()) -> n == 1
        ("lockfail", Left e) -> n == 1 && "PRIMARY CALLBACK FAILURE" `isInfixOf` displayException e
        _ -> False
  unless expected (fail "unexpected historical cleanup result")
