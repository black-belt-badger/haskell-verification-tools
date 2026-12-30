module Main (main) where

import Control.Concurrent (forkFinally, killThread, newEmptyMVar, putMVar, readMVar, takeMVar, tryPutMVar)
import Control.Exception (AsyncException(UserInterrupt), IOException, bracket, displayException, finally,
                          fromException, someExceptionContext, throwTo, try)
import Control.Exception.Context (displayExceptionContext)
import Control.Monad (forM, forM_, unless, when)
import qualified Data.ByteString.Char8 as BS
import Data.List (isInfixOf, sort)
import System.Directory (createDirectory, createDirectoryLink, doesDirectoryExist, listDirectory,
                         removeFile, removePathForcibly)
import System.Environment (setEnv)
import System.Exit (ExitCode(..))
import System.FilePath ((</>))
import System.IO (readFile')
import System.IO.Error (ioeGetErrorString, isPermissionError, tryIOError)
import System.IO.Temp (withSystemTempDirectory)
import System.Posix.Files (setFileMode)
import System.Timeout (timeout)
import Verification.Quint (Check(..), Model, Result(..), modelWorkspace, runCheck, withCompiledModel)

script :: FilePath -> [String] -> IO ()
script path body = do
  writeFile path (unlines (["#!/bin/sh", "set -eu"] ++ body))
  setFileMode path 0o700

main :: IO ()
main = withSystemTempDirectory "quint-artifacts" $ \root -> do
  let bin = root </> "bin"
      cache = root </> "cache"
      temp = root </> "temp"
      model = root </> "Example.qnt"
      events = root </> "events"
  mapM_ createDirectory [bin, cache, temp]
  -- As in #27, use only local stand-ins, including the two pinned digests.
  setEnv "PATH" bin
  setEnv "QUINT_TOOLS_DIR" cache
  setEnv "TMPDIR" temp
  setEnv "EVENTS" events
  writeFile model "module Example {}\n"
  writeFile (cache </> "apalache.tgz") "fixture"
  script (bin </> "java") ["echo openjdk 21.0"]
  script (bin </> "sha256sum")
    [ "case \"$3\" in"
    , "  */quint-linux-amd64) echo f0fd6a0ce630fe581efb36af075d61a33a1d7070645deaca733d94b7860a6ec5;;"
    , "  */apalache.tgz) echo 8ac8488422c30d552735bae11b92a2d014d8e02e8608702acc08f9a2d8a9abb2;;"
    , "  *) exit 88;;"
    , "esac"
    ]
  let complete = "echo fixture > \"$target\""
      prepare extract compile = do
        writeFile events ""
        script (bin </> "tar")
          [ "echo extract >> \"$EVENTS\""
          , "echo extractor-output >&2"
          , "/usr/bin/mkdir -p \"$4/apalache/lib\""
          , "target=\"$4/apalache/lib/apalache.jar\""
          , extract
          ]
        script (cache </> "quint-linux-amd64")
          [ "test \"$1\" = compile"
          , "echo compile >> \"$EVENTS\""
          , "echo compiler-output >&2"
          , "target=\"${4#--out=}\""
          , compile
          ]
      run label extract compile expected fragments = do
        prepare extract compile
        result <- timeout 5000000 . tryIOError $
          withCompiledModel model $ \_ -> appendFile events "callback\n"
        observed <- lines <$> readFile' events
        remaining <- listDirectory temp
        unless (null remaining) $ fail (label ++ " leaked workspace: " ++ show remaining)
        unless (observed == expected) $ fail (label ++ " observed " ++ show observed ++ ", expected " ++ show expected)
        case result of
          Just (Right ()) | null fragments -> pure ()
          Just (Left err) | not (null fragments) &&
            all (\fragment -> fragment `isInfixOf` displayException err) fragments -> pure ()
          Nothing -> fail (label ++ " timed out")
          _ -> fail (label ++ " unexpected result: " ++ show result)
        putStrLn ("PASS " ++ label)
      compiled = ["extract", "compile"]
      compiler = ["quint-linux-amd64 compile", "compiler-output"]
  run "complete" complete complete (compiled ++ ["callback"]) []
  forM_ [ ("missing", ":", "missing")
        , ("empty", ": > \"$target\"", "empty")
        , ("directory", "/usr/bin/mkdir \"$target\"", "regular")
        , ("FIFO", "/usr/bin/mkfifo \"$target\"", "regular")
        , ("symlink", "/usr/bin/ln -s \"$0\" \"$target\"", "regular")
        ] $ \(label, output, reason) -> do
    run (label ++ " TLA") complete output compiled ("Example.tla" : reason : compiler)
    run (label ++ " jar") output complete ["extract"]
      ["tar -xzf", "extractor-output", "apalache.jar", reason]
  run "jar removed during compile" complete (complete ++ "\n/usr/bin/rm \"$APALACHE_JAR\"")
    compiled ("apalache.jar" : "missing" : compiler)
  run "redirected jar directory"
    (unlines [ "/usr/bin/rmdir \"$4/apalache/lib\""
             , "/usr/bin/ln -s \"$QUINT_TOOLS_DIR\" \"$4/apalache/lib\""
             , complete
             ])
    complete ["extract"] ["tar -xzf", "extractor-output", "apalache.jar", "workspace"]
  prepare complete complete
  withCompiledModel model (traceTests (bin </> "java"))
  remaining <- listDirectory temp
  unless (null remaining) $ fail "trace tests leaked a workspace"
  script (bin </> "java") ["echo openjdk 21.0"]
  prepare (complete ++ "\n/usr/bin/chmod 500 \"$4/apalache/lib\"") complete
  checked <- timeout 15000000 $ do
    work <- withCompiledModel model $ \m -> do
      let path = modelWorkspace m
      "fixture\n" <- readFile' (path </> "apalache-dist-0.62.4/apalache/lib/apalache.jar")
      pure path
    residue <- doesDirectoryExist work
    when residue (removePathForcibly work)
    when residue $ fail "read-only archive member leaked"
    putStrLn "PASS read-only archive member cleanup"
    prepare complete complete
    cleanupTests model temp cache bin
  unless (checked == Just ()) $ fail "cleanup tests timed out"

data Outcome = Success | Failure | Cancel deriving (Eq, Show)

-- Keep a live peer while #27's callback exits normally, fails or is
-- cancelled. Deny only removal from the test's private temporary parent.
cleanupTests :: FilePath -> FilePath -> FilePath -> FilePath -> IO ()
cleanupTests model temp cache bin = do
  let jar work = work </> "apalache-dist-0.62.4/apalache/lib/apalache.jar"
      java = bin </> "java"
      check = Check "I" "S" ["ok"] []
  withCompiledModel model $ \peer -> do
    let peerRoot = modelWorkspace peer
    failures <- forM [(locked, outcome) | locked <- [False, True], outcome <- [Success, Failure, Cancel]] $
      \(locked, outcome) -> do
        entered <- newEmptyMVar
        done <- newEmptyMVar
        block <- newEmptyMVar
        let callback m = do
              let work = modelWorkspace m
              createDirectoryLink peerRoot (work </> "peer")
              createDirectoryLink cache (work </> "cache")
              when locked (setFileMode temp 0o500)
              putMVar entered (Just work)
              case outcome of
                Success -> pure ()
                Failure -> fail "PRIMARY"
                Cancel -> takeMVar block
            start = forkFinally (withCompiledModel model callback) $ \result -> do
              _ <- tryPutMVar entered Nothing
              putMVar done result
            observe tid = do
              started <- readMVar entered
              case started of
                Nothing -> takeMVar done >>= fail . ("callback not reached: " ++) . show
                Just work -> do
                  when (outcome == Cancel) (throwTo tid UserInterrupt)
                  result <- takeMVar done
                  pure (work, result)
        (work, result) <- bracket start killThread observe `finally` setFileMode temp 0o700
        residue <- doesDirectoryExist work
        let reported err = work `isInfixOf` displayExceptionContext (someExceptionContext err)
            ok = case (outcome, result) of
              (Success, Right ()) -> not locked
              (Success, Left err) -> locked && work `isInfixOf` displayException err
              (Failure, Left err) ->
                fmap ioeGetErrorString (fromException err :: Maybe IOException) == Just "PRIMARY" &&
                reported err == locked
              (Cancel, Left err) -> fromException err == Just UserInterrupt && reported err == locked
              _ -> False
            label = show outcome ++ " denied=" ++ show locked
        when residue (removePathForcibly work)
        peerJar <- readFile' (jar peerRoot)
        cached <- readFile' (cache </> "apalache.tgz")
        unless (peerJar == "fixture\n" && cached == "fixture") $ fail "peer or cache damaged"
        if ok && residue == locked then putStrLn ("PASS cleanup " ++ label) >> pure []
          else pure [label ++ " residue=" ++ show residue ++ " result=" ++ show result]
    unless (null (concat failures)) $ fail (unlines (concat failures))
    script java ["echo peer"]
    result <- runCheck peer check
    unless (diagnostics result == BS.pack "peer\n") $ fail "peer check failed"
    script java ["/usr/bin/chmod 500 .."]
    denied <- tryIOError (runCheck peer check) `finally` setFileMode peerRoot 0o700
    [child] <- filter ("tlc" `isInfixOf`) <$> listDirectory peerRoot
    case denied of
      Left err | (peerRoot </> child) `isInfixOf` displayException err -> putStrLn "PASS TLC cleanup"
      _ -> fail ("lost TLC cleanup failure " ++ show denied)
  [] <- listDirectory temp
  -- The local curl fails after locking the cache parent. Its primary
  -- failure and the private staging path must both reach the caller.
  script java ["echo openjdk 21.0"]
  removeFile (cache </> "quint-linux-amd64")
  script (bin </> "curl") ["/usr/bin/chmod 500 \"$QUINT_TOOLS_DIR\"", "echo OFFLINE >&2", "exit 7"]
  staged <- try (withCompiledModel model (const (pure ()))) `finally` setFileMode cache 0o700
  [stage] <- filter (".download" `isInfixOf`) <$> listDirectory cache
  case staged of
    Left err | "OFFLINE" `isInfixOf` displayException err,
               (cache </> stage) `isInfixOf` displayExceptionContext (someExceptionContext err) ->
      putStrLn "PASS staging cleanup"
    _ -> fail ("lost staging cleanup failure " ++ show staged)
  [] <- listDirectory temp
  removePathForcibly (cache </> stage)

-- #27 used a local TLC stand-in that wrote a diagnostic and exited 12.
-- The runner transports regular-file bytes. Only the consumer interprets them.
traceTests :: FilePath -> Model -> IO ()
traceTests java model = do
  let diagnostic = "Error: diagnostic\n\255\0"
      raw = " {\"level\":2}\n"
      violation = ExitFailure 12
      cases =
        [ ("absent", ":", violation, Right Nothing)
        , ("absent on success", ":", ExitSuccess, Right Nothing)
        , ("raw bytes", "printf ' {\"level\":2}\\n' > trace.json", violation, Right (Just raw))
        , ("empty file", ": > trace.json", violation, Right (Just ""))
        , ("malformed JSON", "printf '{' > trace.json", violation, Right (Just "{"))
        , ("directory", "/usr/bin/mkdir trace.json", violation, Left "regular")
        , ("FIFO", "/usr/bin/mkfifo trace.json", violation, Left "regular")
        , ("symlink", "/usr/bin/ln -s check.cfg trace.json", violation, Left "regular")
        , ("loop", "/usr/bin/ln -s trace.json trace.json", violation, Left "regular")
        , ("dangling link on success", "/usr/bin/ln -s missing trace.json", ExitSuccess, Left "regular")
        , ("denied read", "echo trace > trace.json\n/usr/bin/chmod 000 trace.json", violation, Left "denied")
        ]
  initial <- listDirectory (modelWorkspace model)
  failures <- forM cases $ \(label, body, code, expected) -> do
    script java ["printf 'Error: diagnostic\\n\\377\\000' >&2", body,
                 if code == ExitSuccess then "exit 0" else "exit 12"]
    result <- timeout 5000000 . tryIOError $ runCheck model (Check "I" "S" ["ok"] [])
    remaining <- listDirectory (modelWorkspace model)
    unless (sort remaining == sort initial) $ fail (label ++ " leaked a check directory")
    let ok = case (expected, result) of
          (Right bytes, Just (Right actual)) ->
            actual == Result code (BS.pack diagnostic) Nothing (BS.pack <$> bytes)
          (Left reason, Just (Left err)) ->
            all (`isInfixOf` displayException err) ["trace.json", show code, diagnostic] &&
              (if reason == "denied" then isPermissionError err else isInfixOf reason (displayException err))
          _ -> False
    if ok then putStrLn ("PASS TLC trace " ++ label) >> pure []
          else pure [label ++ " got " ++ show result]
  unless (null (concat failures)) $ fail (unlines (concat failures))
