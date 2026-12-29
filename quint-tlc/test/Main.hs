module Main (main) where

import Verification.Quint.Process
import Control.Concurrent (threadDelay)
import Control.Exception (IOException, displayException, try)
import Control.Monad (unless)
import qualified Data.ByteString.Char8 as BS
import Data.List (isInfixOf)
import System.Directory (doesFileExist)
import System.Exit (ExitCode(..))
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory)

main :: IO ()
main = withSystemTempDirectory "quint-process-test" $ \work -> do
  let child = "(sleep 2; touch escaped) & "
  (code, out) <- runLogged work Nothing 5 "sh" ["-c", child ++ "echo failed >&2; exit 3"]
  unless (code == ExitFailure 3 && BS.unpack out == "failed\n") $
    fail "lost nonzero exit or diagnostics"
  result <- try (runLogged work Nothing 1 "sh" ["-c", child ++ "echo blocked >&2; wait"])
  case result of
    Left err | all (`isInfixOf` displayException (err :: IOException)) ["timed out", "blocked"] -> pure ()
    _ -> fail "expected a timeout with captured diagnostics"
  threadDelay 2200000
  escaped <- doesFileExist (work </> "escaped")
  unless (not escaped) $ fail "a descendant survived cleanup"
