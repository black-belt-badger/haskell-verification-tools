{-# LANGUAGE TypeApplications #-}
import Verification.Quint
import System.Directory
import System.Environment
import Control.Exception
import Control.Monad
import System.FilePath
import System.Timeout
import Control.Concurrent
import qualified Data.ByteString.Char8 as B
import System.IO.Error
import Data.List (isInfixOf)
main = do
  let compile = withCompiledModel "Example.qnt"
      assertResult name yes = putStrLn (name ++ " = " ++ show yes) >> unless yes (fail name)
      checkArtifacts m = do
        let w = modelWorkspace m
        x <- doesFileExist (w </> "Example.tla")
        y <- doesFileExist (w </> "apalache-dist-0.62.4/apalache/lib/apalache.jar")
        pure (x,y)
  setEnv "FIXTURE" "normal"
  copyFile "writable.tgz" "cache/apalache.tgz"
  x <- compile checkArtifacts
  n <- listDirectory "temp"
  assertResult "writable archive, jar + TLA, no residue" (x == (True,True) && null n)
  setEnv "FIXTURE" "no-tla"
  y <- compile checkArtifacts
  assertResult "jar exists, callback entered despite missing TLA" (y == (False,True))
  setEnv "FIXTURE" "normal"
  copyFile "readonly.tgz" "cache/apalache.tgz"
  z <- compile checkArtifacts
  ns <- listDirectory "temp"
  let jar dir = "temp" </> dir </> "apalache-dist-0.62.4/apalache/lib/apalache.jar"
  leftover <- mapM (doesFileExist . jar) ns
  assertResult "readonly archive member directory, jar + TLA, successful callback, leftover jar" (z == (True,True) && leftover == [True])
  timed <- timeout 400000 $ compile $ \m -> checkArtifacts m >> writeFile "entered" "yes" >> threadDelay 2000000
  started <- doesFileExist "entered"
  new <- listDirectory "temp"
  assertResult "cancelled callback reached and cancellation preserved despite second leftover" (started && timed == Nothing && length new == 2)
  let test v expected = do
        setEnv "FIXTURE" v
        r <- try @IOException (typecheckModel "Example.qnt")
        let got = either (const False) (const True) r
        assertResult (v ++ " accepted " ++ show expected) (got == expected)
  test "valid" True
  test "errors-first" False
  test "empty-first" True
  test "empty-first-nonzero" False
