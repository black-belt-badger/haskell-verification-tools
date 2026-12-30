module Verification.Quint.Process (runLogged, runLoggedIn, requireSuccess) where

import Control.Exception (bracket, finally, mask)
import Control.Monad (unless, void)
import qualified Data.ByteString.Char8 as BS
import Foreign.C.String (peekCString, withCString)
import System.Exit (ExitCode(..))
import System.IO (hClose)
import System.IO.Error (catchIOError, isDoesNotExistError)
import System.IO.Temp (withTempFile)
import System.Posix.Signals (sigKILL, signalProcessGroup)
import System.Process
import System.Timeout (timeout)

-- A single file preserves interleaved diagnostics without pipe backpressure.
-- Each invocation owns its process group, including Quint's Java subprocess.
runLogged :: FilePath -> Maybe [(String, String)] -> Int -> FilePath -> [String]
          -> IO (ExitCode, BS.ByteString)
runLogged work = runLoggedIn work (Just work)

-- A relative model path must retain its meaning without putting logs
-- or generated files in the caller's source directory.
runLoggedIn :: FilePath -> Maybe FilePath -> Maybe [(String, String)] -> Int -> FilePath -> [String]
            -> IO (ExitCode, BS.ByteString)
runLoggedIn work directory environment seconds command args =
  withTempFile work "command.log" $ \path output -> do
    -- process encodes argv with the foreign encoding. Under LC_ALL=C this
    -- can silently drop characters and select a different existing model.
    mapM_ checkArgument (command : args)
    let spec = (proc command args)
          { cwd = directory, env = environment, std_in = NoStream
          , std_out = UseHandle output, std_err = UseHandle output
          , create_group = True }
    status <- mask $ \restore -> bracket
      (do (_, _, _, child) <- createProcess spec
          pid <- getPid child
          pure (child, pid))
      (\(child, pid) -> do
          let killGroup group = signalProcessGroup sigKILL group `catchIOError` \err ->
                unless (isDoesNotExistError err) (ioError err)
          mapM_ killGroup pid `finally` void (waitForProcess child))
      (\(child, _) -> restore (timeout (seconds * 1000000) (waitForProcess child)))
    hClose output
    logBytes <- BS.readFile path
    case status of
      Just code -> pure (code, logBytes)
      Nothing -> ioError . userError $
        unwords (command : args) ++ " timed out after " ++ show seconds ++ "s\n" ++ BS.unpack logBytes
  where
    checkArgument arg = do
      actual <- withCString arg peekCString
      unless (actual == arg) $ fail "Lossy process argument encoding. Use UTF-8 and avoid NUL."

requireSuccess :: FilePath -> Maybe [(String, String)] -> Int -> FilePath -> [String] -> IO BS.ByteString
requireSuccess work environment seconds command args = do
  (code, output) <- runLogged work environment seconds command args
  unless (code == ExitSuccess) . ioError . userError $
    unwords (command : args) ++ " failed (" ++ show code ++ ")\n" ++ BS.unpack output
  pure output
