module Main (main) where

import Verification.Quint.Process
import Verification.Quint.Typecheck
import Control.Concurrent (threadDelay)
import Control.Exception (IOException, bracket, displayException, try)
import Control.Monad (unless, void)
import qualified Data.ByteString.Char8 as BS
import Data.List (isInfixOf)
import Foreign.C.Types (CInt(..))
import System.Directory (doesFileExist)
import System.Exit (ExitCode(..))
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory, withTempDirectory)
import System.Posix.Files (setFileMode)
import System.Timeout (timeout)

main :: IO ()
main = withSystemTempDirectory "quint-process-test" $ \work -> do
  orderTests work
  reaperTests work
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

foreign import ccall unsafe "observe_start" observeStart :: CInt -> IO ()
foreign import ccall unsafe "observe_current" observeCurrent :: IO CInt
foreign import ccall unsafe "observe_finish" observeFinish :: IO CInt

-- A stop must see an exited (1) or live (0) direct child, never ECHILD
-- (-1). At return the same PID must already have been reaped.
orderTests :: FilePath -> IO ()
orderTests work = do
  let run seconds body = runLogged work Nothing seconds "sh" ["-c", body]
      observe label expected action = void $ bracket (observeStart 0)
        (\_ -> do
          state <- observeFinish
          unless (state == expected) $
            fail (label ++ ": expected child state " ++ show expected ++ ", got " ++ show state))
        (const action)
  observe "success" 1 $ run 4 "exit 0" >>= \(code, _) ->
    unless (code == ExitSuccess) $ fail "expected success"
  observe "inherited log writer" 1 $ run 4 "sleep 0.2 & exit 0" >>= \(code, _) ->
    unless (code == ExitSuccess) $ fail "expected leader exit"
  observe "nonzero" 1 $ run 4 "echo failure >&2; exit 17" >>= \(code, out) ->
    unless (code == ExitFailure 17 && BS.unpack out == "failure\n") $ fail "expected exit 17"
  observe "deadline" 0 $ do
    result <- try (run 1 "exec sleep 1.6")
    case result of
      Left err | "timed out" `isInfixOf` displayException (err :: IOException) -> pure ()
      _ -> fail "expected deadline"
  observe "cancellation" 0 $ do
    result <- timeout 300000 (run 4 "exec sleep 1")
    unless (result == Nothing) $ fail "expected cancellation"
  putStrLn "PASS leader waitable at stop and reaped on return for exit, failure, timeout and cancellation"

-- Inject a denied stop in the test binary only. These children exit by
-- themselves. The observer never waits on behalf of the production reaper.
reaperTests :: FilePath -> IO ()
reaperTests work = do
  let command duration = runLogged work Nothing 1 "sleep" [duration]
      awaitReap = do
        state <- observeCurrent
        unless (state == -1) (threadDelay 20000 >> awaitReap)
      check label action = void $ bracket (observeStart 1) (const observeFinish) $ \_ -> do
        ok <- action
        live <- observeCurrent
        unless (ok && live == 0) $ fail (label ++ ": expected return while child was live")
        reaped <- timeout 4000000 awaitReap
        unless (reaped == Just ()) $ fail (label ++ ": no background reap")
  check "cancel during release" $ do
    result <- timeout 1500000 (command "2.2")
    pure (result == Nothing)
  check "bounded cleanup" $ do
    result <- timeout 4000000 (try (command "5"))
    pure $ case result of
      Just (Left err) -> "reap" `isInfixOf` displayException (err :: IOException)
      _ -> False
  putStrLn "PASS supervised reap after caller cancellation and cleanup deadline"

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
