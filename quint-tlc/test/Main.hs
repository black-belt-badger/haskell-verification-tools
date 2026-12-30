module Main (main) where

import Verification.Quint.Process
import Verification.Quint.Typecheck
import Control.Concurrent (threadDelay)
import Control.Exception (IOException, displayException, try)
import Control.Monad (unless, void)
import qualified Data.ByteString.Char8 as BS
import Data.List (isInfixOf)
import System.Directory (doesFileExist)
import System.Exit (ExitCode(..))
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory, withTempDirectory)
import System.Posix.Files (setFileMode)
import System.Timeout (timeout)

main :: IO ()
main = withSystemTempDirectory "quint-process-test" $ \work -> do
  typecheckTests work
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
  leaked <- doesFileExist (work </> "cancel-leak")
  unless (not leaked) $ fail "a typecheck descendant survived cancellation"

-- Exercise the private command boundary without replacing the public
-- digest check or requiring release downloads in the fast test suite.
typecheckTests :: FilePath -> IO ()
typecheckTests root = do
  let executable = root </> "fake-quint"
      script body = do
        writeFile executable $ unlines
          [ "#!/bin/sh"
          , "test \"$1\" = typecheck && test \"$2\" = --out && test \"$3\" = \"$QUINT_HOME/typed.json\" || exit 98"
          , "echo diagnostic >&2"
          , body ]
        setFileMode executable 0o700
      run seconds work = runTypecheck work executable seconds "relative/Example.qnt"
      fresh body = script body >> withTempDirectory root "run" (run 2)
      refuse expected action = do
        result <- try action
        case result of
          Left err | all (`isInfixOf` displayException (err :: IOException)) expected -> pure ()
                   | otherwise -> fail ("unexpected failure: " ++ displayException err)
          Right _ -> fail ("accepted invalid typecheck: " ++ show expected)
      output json = "printf '%s' '" ++ json ++ "' > \"$3\""
      envelope stage errors modules fields =
        "{\"stage\":\"" ++ stage ++ "\",\"errors\":" ++ errors ++ ",\"modules\":" ++ modules ++ fields ++ "}"
      one = "[{\"name\":\"Example\",\"declarations\":[]}]"
      maps = ",\"table\":{},\"types\":{},\"effects\":{}"
      good = envelope "typechecking" "[]" one maps
      bad reason json = refuse [reason, "diagnostic"] (fresh (output json))
  result <- fresh ("test \"$4\" = relative/Example.qnt || exit 97\n" ++ output good)
  unless (typedJSON result == BS.pack good && typecheckDiagnostics result == BS.pack "diagnostic\n") $
    fail "lost original JSON or diagnostics"
  refuse ["missing Quint", "diagnostic"] (fresh "exit 0")
  refuse ["Lossy process argument"] $
    withTempDirectory root "truncated" (\work -> runTypecheck work executable 2 "a.qnt\0b.qnt")
  refuse ["ExitFailure 4", "diagnostic"] (fresh (output good ++ "\nexit 4"))
  refuse ["expected regular"] (fresh "ln -s \"$0\" \"$3\"")
  withTempDirectory root "stale" $ \work -> do
    writeFile (work </> "typed.json") good
    script "exit 0"
    refuse ["pre-existing"] (run 2 work)
  bad "invalid Quint output" "{"
  bad "unexpected Quint stage" (envelope "parsing" "[]" one maps)
  bad "type mismatch" (envelope "typechecking" "[{\"explanation\":\"type mismatch\"}]" one maps)
  bad "no Quint modules" (envelope "typechecking" "[]" "[]" maps)
  bad "declarations" (envelope "typechecking" "[]" "[{\"name\":\"Example\"}]" maps)
  bad "types" (envelope "typechecking" "[]" one ",\"table\":{}")
  bad "errors" "{\"stage\":\"typechecking\"}"
  script (output good ++ "\nsleep 30")
  refuse ["timed out", "diagnostic"] (withTempDirectory root "timeout" (run 1))
  script $ unlines [output good, "root=$(dirname \"$QUINT_HOME\")",
                    "(sleep 2; touch \"$root/cancel-leak\") &",
                    "touch \"$root/started\"", "wait"]
  cancelled <- timeout 1000000 (withTempDirectory root "cancel" (void . run 20))
  started <- doesFileExist (root </> "started")
  unless (started && cancelled == Nothing) $ fail "expected cancellation during typechecking"
