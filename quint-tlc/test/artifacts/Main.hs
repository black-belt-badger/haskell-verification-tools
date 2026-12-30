module Main (main) where

import Control.Exception (displayException)
import Control.Monad (forM_, unless)
import Data.List (isInfixOf)
import System.Directory (createDirectory, listDirectory)
import System.Environment (setEnv)
import System.FilePath ((</>))
import System.IO (readFile')
import System.IO.Error (tryIOError)
import System.IO.Temp (withSystemTempDirectory)
import System.Posix.Files (setFileMode)
import System.Timeout (timeout)
import Verification.Quint (withCompiledModel)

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
      run label extract compile expected fragments = do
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
