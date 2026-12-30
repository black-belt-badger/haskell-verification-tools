{-# LANGUAGE TypeApplications #-}
import qualified Verification.Quint as Q
import Verification.Quint.Process
import Control.Exception
import System.Directory
import System.Environment
import System.FilePath
import System.Posix.Files
import Control.Monad
import System.Timeout (timeout)

showOutcome label act = do
  putStrLn ("-- " ++ label)
  try @SomeException act >>= either (putStrLn . displayException) print

main = do
  work <- getEnv "TMPDIR"
  let invoke mode = setEnv "PROBE_MODE" mode >> Q.typecheckModel "Fixture.qnt"
  mapM_ (\mode -> showOutcome mode (invoke mode))
    ["valid", "nonzero", "unreadable", "duplicate", "malformed-errors"]
  let logProbe body = requireSuccess work Nothing 1 "/bin/sh" ["-c", "echo useful >&2; " ++ body]
  showOutcome "lost log + exit" (logProbe "rm -- \"$(readlink /proc/$$/fd/1)\"; exit 23")
  showOutcome "lost log + timeout" (logProbe "rm -- \"$(readlink /proc/$$/fd/1)\"; exec sleep 4")
  let compile = Q.withCompiledModel "Fixture.qnt"
  showOutcome "missing module" (compile (\m -> doesFileExist (Q.modelWorkspace m </> "Fixture.tla")))
  showOutcome "non-file trace" (compile (\m -> Q.runCheck m (Q.Check "I" "S" ["ok"] [])))
  setEnv "PROBE_MODE" "fifo"
  showOutcome "FIFO trace, external timeout" (timeout 1500000 (compile (\m -> Q.runCheck m (Q.Check "I" "S" ["ok"] []))))
  setEnv "PROBE_MODE" "deny"
  showOutcome "unreadable trace" (compile (\m -> Q.runCheck m (Q.Check "I" "S" ["ok"] [])))
  let finalize action = (compile (\_ -> setFileMode work 0o500 >> action))
                          `finally` setFileMode work 0o700
  showOutcome "cleanup denial after callback success" (finalize (pure ()))
  showOutcome "cleanup denial after callback failure" (finalize (fail "PRIMARY" :: IO ()))
  showOutcome "workspace mode denial after callback success" (compile (\m -> setFileMode (Q.modelWorkspace m) 0o500))
  listDirectory work >>= print
