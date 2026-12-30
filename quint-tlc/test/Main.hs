module Main (main) where

import Verification.Quint.Process
import Verification.Quint.Typecheck
import Control.Concurrent (forkFinally, newEmptyMVar, putMVar, takeMVar, threadDelay)
import Control.Exception (AsyncException(UserInterrupt), IOException, bracket, displayException,
                          fromException, someExceptionContext, throwTo, try)
import Control.Exception.Context (displayExceptionContext)
import Control.Monad (forM, forM_, unless, void)
import qualified Data.ByteString.Char8 as BS
import Data.List (isInfixOf, isPrefixOf)
import Foreign.C.Types (CInt(..))
import System.Directory (doesFileExist, listDirectory, removeFile)
import System.Exit (ExitCode(..))
import System.FilePath ((</>))
import System.IO.Error (ioeGetErrorString, isPermissionError, tryIOError)
import System.IO.Temp (withSystemTempDirectory, withTempDirectory)
import System.Posix.Files (setFileMode)
import System.Timeout (timeout)

main :: IO ()
main = withSystemTempDirectory "quint-process-test" $ \work -> do
  orderTests work
  reaperTests work
  outcomeTests work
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
      Just (Left err) -> all (`isInfixOf` displayException (err :: IOException))
        ["timed out after 1s", "group stop failed", "reap failed"]
      _ -> False
  putStrLn "PASS supervised reap after caller cancellation and cleanup deadline"

-- Real group cleanup or injected EPERM, each with a present or unlinked
-- log. Only the child knows the marker as one contiguous string.
outcomeTests :: FilePath -> IO ()
outcomeTests root = forM_ [False, True] $ \deny -> forM_ [False, True] $ \lost ->
  withTempDirectory root "outcome" $ \work -> do
    let prefix = "printf 'MAR%s\\n' KER >&2; " ++
          if lost then "rm -- \"$(readlink /proc/$$/fd/1)\" || exit 99; " else ""
        run seconds body = runLogged work Nothing seconds "sh" ["-c", prefix ++ body]
        command body = "sh -c " ++ prefix ++ body
        secondary msg = and
          [ ("group stop failed" `isInfixOf` msg) == deny
          , ("log path failed" `isInfixOf` msg) == lost
          , "MARKER\n" `isInfixOf` msg ]
        observe expected action = bracket (observeStart (if deny then 1 else 2))
          (\_ -> do
            state <- observeFinish
            unless (state == expected) $ fail ("unexpected child state " ++ show state))
          (const action)
        check body expected primary = do
          result <- observe (maybe 0 (const 1) expected) (timeout 4000000 (try (run 1 body)))
          case result of
            Just (Right (code, out)) | not (deny || lost), Just code == expected,
                                       out == BS.pack "MARKER\n" -> pure ()
            Just (Left err) | deny || lost || expected == Nothing,
                              let msg = ioeGetErrorString err,
                              (command body ++ primary ++ "\n") `isPrefixOf` msg, secondary msg -> pure ()
            _ -> fail ("unexpected command outcome " ++ show result)
    check "exit 17" (Just (ExitFailure 17)) " exited (ExitFailure 17)"
    check "exit 23" (Just (ExitFailure 23)) " exited (ExitFailure 23)"
    check "exit 0" (Just ExitSuccess) " exited (ExitSuccess)"
    check "exec sleep 1.6" Nothing " timed out after 1s"
    cancelled <- observe 0 (timeout 300000 (run 5 "exec sleep 1"))
    unless (cancelled == Nothing) $ fail "lost outer timeout token"
    let ready = work </> "ready"
        body = "touch ready; exec sleep 1.6"
        started = doesFileExist ready >>= \ok -> unless ok (threadDelay 10000 >> started)
    result <- observe 0 $ do
      done <- newEmptyMVar
      tid <- forkFinally (run 5 body) (putMVar done)
      active <- timeout 800000 started
      unless (active == Just ()) $ fail "child did not start"
      throwTo tid UserInterrupt
      timeout 4000000 (takeMVar done)
    case result of
      Just (Left err) | fromException err == Just UserInterrupt,
                        let context = displayExceptionContext (someExceptionContext err),
                        command body `isInfixOf` context, secondary context -> pure ()
      _ -> fail ("lost cancellation or its context " ++ show result)
    removeFile ready
    remaining <- listDirectory work
    unless (null remaining) $ fail ("residual logs " ++ show remaining)
    putStrLn ("PASS primary outcomes and diagnostics, denied=" ++ show deny ++ ", lost=" ++ show lost)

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
  -- #27: a successful command reported both success and failure. Neither
  -- key order may turn that ambiguous output into a TypecheckResult.
  let failure = "[{\"explanation\":\"failure\"}]"
      conflict = envelope "typechecking" ("[],\"errors\":" ++ failure) one maps
      duplicate key json = bad ("duplicate JSON key " ++ show key) json
      moduleWith fields = envelope "typechecking" "[]" ("[{" ++ fields ++ "}]") maps
      valid = " \n" ++ envelope "typechecking" "[]"
        "[{\"name\":\"Ex\\u0061mple\",\"declarations\":[]},{\"name\":\"Other\",\"declarations\":[]}]" maps ++ "\n"
  checked <- timeout 10000000 $ do
    duplicate "errors" conflict
    duplicate "errors" (envelope "typechecking" (failure ++ ",\"errors\":[]") one maps)
    duplicate "errors" (envelope "typechecking" "[],\"\\u0065rrors\":[]" one maps)
    duplicate "stage" (envelope "typechecking" "[]" one (maps ++ ",\"stage\":\"parsing\""))
    duplicate "modules" (envelope "typechecking" "[]" one (maps ++ ",\"modules\":[]"))
    duplicate "name" (moduleWith "\"name\":\"Example\",\"n\\u0061me\":\"Other\",\"declarations\":[]")
    duplicate "declarations" (moduleWith "\"name\":\"Example\",\"declarations\":[],\"declarations\":[]")
    duplicate "id" (moduleWith "\"name\":\"Example\",\"declarations\":[{\"id\":1,\"id\":2}]")
    refuse ["ExitFailure 23", "duplicate JSON key", "diagnostic"] (fresh (output conflict ++ "\nexit 23"))
    accepted <- fresh (output valid)
    unless (typedJSON accepted == BS.pack valid && typecheckDiagnostics accepted == BS.pack "diagnostic\n") $
      fail "changed whitespace, escapes or diagnostics in valid typecheck output"
  case checked of
    Nothing -> fail "duplicate-key tests timed out"
    Just () -> putStrLn "PASS conflicting Quint keys, escapes, nested objects, nonzero exit and exact bytes"
  -- #27: a failed read or one bad record used to hide other evidence.
  let located = "{\"explanation\":\"original\",\"locs\":[{\"source\":\"Lib.qnt\",\"start\":{\"line\":2,\"col\":4}}]}"
      mixed records = output ("{\"stage\":\"typechecking\",\"errors\":[" ++ records ++ "],\"message\":\"summary\"}")
      evidence = ["summary", "Lib.qnt:3:5: original", "explanation"]
      cases =
        [ ("absent", ":", ["missing Quint"])
        , ("unreadable", output good ++ "\nchmod 000 \"$3\"", ["typed.json"])
        , ("last malformed", mixed (located ++ ",{}"), evidence)
        , ("first malformed", mixed ("{}," ++ located), evidence)
        , ("non-object", mixed (located ++ ",null,{\"explanation\":\"second\"}"),
           ["summary", "Lib.qnt:3:5: original", "second", "errors[1]"])
        , ("original probe", mixed "{\"explanation\":\"original\"},{}", ["summary", "original", "explanation"])
        ]
  observed <- timeout 10000000 $ do
    refuse ["relative/Example.qnt", "ExitFailure 23", "diagnostic", "command failed despite valid output"]
      (fresh (output good ++ "\nexit 23"))
    forM [(code, entry) | code <- [ExitSuccess, ExitFailure 23], entry <- cases] $
      \(code, (label, body, expected)) -> do
        let ending = if code == ExitSuccess then "\nexit 0" else "\nexit 23"
            required = ["relative/Example.qnt", show code, "diagnostic\n"] ++ expected
        outcome <- tryIOError (fresh (body ++ ending))
        case outcome of
          Left err | all (`isInfixOf` displayException err) required
                   , label /= "unreadable" || isPermissionError err -> pure []
          _ -> pure [label ++ " " ++ show code ++ " got " ++ show outcome]
  case concat <$> observed of
    Nothing -> fail "typecheck diagnostics timed out"
    Just [] -> putStrLn "PASS Quint diagnostics on success and exit 23, absent, unreadable and mixed records"
    Just failures -> fail (unlines failures)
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
