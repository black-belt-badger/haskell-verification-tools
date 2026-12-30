module Verification.Quint
  ( Model, modelWorkspace, compilerEndpoint, withCompiledModel
  , Check(..), Result(..), Coverage(..), runCheck
  , TypecheckResult(..), typecheckModel
  ) where

import Verification.Quint.Process (requireSuccess, runLogged)
import Verification.Quint.Typecheck (TypecheckResult(..), runTypecheck)
import Control.Exception (SomeException, annotateIO, bracket, displayException, mask,
                          someExceptionContext, throwIO, try)
import Control.Exception.Annotation (ExceptionAnnotation(..), SomeExceptionAnnotation(..))
import Control.Exception.Context (getAllExceptionAnnotations)
import Control.Monad (forM_, unless, void, when)
import qualified Data.ByteString.Char8 as BS
import Data.Maybe (listToMaybe, mapMaybe)
import Network.Socket
import System.Directory
import System.Environment (getEnvironment, lookupEnv)
import System.Exit (ExitCode)
import System.FilePath
import System.IO (IOMode(ReadMode), withBinaryFile)
import System.IO.Temp (createTempDirectory, getCanonicalTemporaryDirectory)
import System.IO.Error (ioeGetLocation, ioeSetFileName, ioeSetLocation, isAlreadyInUseError,
                        isDoesNotExistError, modifyIOError, tryIOError)
import System.Posix.Files (getFileStatus, getSymbolicLinkStatus, isRegularFile, setFileMode)
import Text.Read (readMaybe)

data Model = Model
  { modelWorkspace :: FilePath
  , compilerEndpoint :: String
  , tlaPath :: FilePath
  , jarPath :: FilePath
  }

data Check = Check
  { initialState :: String
  , nextStep :: String
  , invariants :: [String]
  , tlcFlags :: [String]
  } deriving (Eq, Show)

data Coverage = Coverage
  { generated :: Integer, distinct :: Integer, queued :: Integer
  } deriving (Eq, Show)

data Result = Result
  { exitCode :: ExitCode
  , diagnostics :: BS.ByteString
  , coverage :: Maybe Coverage
  , traceJSON :: Maybe BS.ByteString
  } deriving (Eq, Show)

newtype CleanupFailure = CleanupFailure String

instance ExceptionAnnotation CleanupFailure where
  displayExceptionAnnotation (CleanupFailure message) = message

-- Only remove the directory allocated here. Extracted directories may be
-- read-only. Keep the original exception (including cancellation) primary.
withPrivateDirectory :: FilePath -> String -> (FilePath -> IO a) -> IO a
withPrivateDirectory parent prefix action = mask $ \restore -> do
  path <- createTempDirectory parent prefix
  outcome <- try (restore (action path))
  cleanup <- tryIOError (removePathForcibly path)
  -- On GHC 9.10 throwIO replaces the context. Carry command and nested
  -- cleanup annotations across this boundary without wrapping the exception.
  let rethrow :: SomeException -> IO b
      rethrow err = foldr (\(SomeExceptionAnnotation note) -> annotateIO note)
                          (throwIO err) (getAllExceptionAnnotations (someExceptionContext err))
      describe err = "Quint cleanup failed for " ++ path ++ ": " ++ displayException err
  case (outcome, cleanup) of
    (Right value, Right ()) -> pure value
    (Left primary, Right ()) -> rethrow primary
    (Right _, Left err) -> fail (describe err)
    (Left primary, Left err) -> annotateIO (CleanupFailure (describe err)) (rethrow primary)

-- Download into private staging on the cache filesystem. Only complete,
-- verified files are published. Concurrent publishers install identical bytes.
asset :: FilePath -> FilePath -> String -> String -> String -> IO FilePath
asset work cache name url expected = do
  let cached = cache </> name
      target = work </> name
      verify path = do
        digest <- requireSuccess work Nothing 90 "sha256sum" ["--zero", "--", path]
        unless (take 1 (words (BS.unpack digest)) == [expected]) . ioError . userError $
          "Incorrect SHA-256 for " ++ name ++ " (cache: " ++ cached ++ ")"
  -- Opening a named pipe for copying would block before any timed process.
  entry <- tryIOError (getFileStatus cached)
  case entry of
    Right status -> do
      unless (isRegularFile status) $ fail ("Expected regular cached asset: " ++ cached)
      copyFile cached target
      verify target
    Left err | not (isDoesNotExistError err) -> ioError err
    Left _ -> withPrivateDirectory cache ".download" $ \stage -> do
      let fresh = stage </> name
      void $ requireSuccess work Nothing 180 "curl"
        ["-fsSL", "--retry", "2", "--max-time", "120", "-o", fresh, url]
      verify fresh
      copyFile fresh target
      renameFile fresh cached
  pure target

-- Keep a UDP reservation on the chosen TCP port number for the compile.
-- Other runner processes cannot select the same number in the handoff
-- between closing the TCP probe and Quint starting its own TCP listener.
withEndpoint :: (String -> IO a) -> IO a
withEndpoint use = bracket (socket AF_INET Datagram defaultProtocol) close $ \lease -> do
  let loopback = tupleToHostAddress (127, 0, 0, 1)
      reserve = bracket (socket AF_INET Stream defaultProtocol) close $ \probe -> do
        bind probe (SockAddrInet 0 loopback)
        port <- socketPort probe
        result <- tryIOError (bind lease (SockAddrInet port loopback))
        case result of
          Left err | isAlreadyInUseError err -> pure Nothing
          Left err -> ioError err
          Right () -> pure (Just port)
      choose = reserve >>= maybe choose pure
  port <- choose
  use ("localhost:" ++ show port)

withWorkspace :: (FilePath -> FilePath -> IO a) -> IO a
withWorkspace action = do
  override <- lookupEnv "QUINT_TOOLS_DIR"
  cache <- maybe (getXdgDirectory XdgCache "quint-tlc") makeAbsolute override
  createDirectoryIfMissing True cache
  temp <- getCanonicalTemporaryDirectory
  withPrivateDirectory temp "quint-tlc" (action cache)

quintExecutable :: FilePath -> FilePath -> IO FilePath
quintExecutable work cache = do
  quint <- asset work cache "quint-linux-amd64"
    "https://github.com/quint-co/quint/releases/download/v0.35.1/quint-linux-amd64"
    "f0fd6a0ce630fe581efb36af075d61a33a1d7070645deaca733d94b7860a6ec5"
  setFileMode quint 0o700
  pure quint

-- | Typecheck from the caller's directory. No JVM or compiler session.
typecheckModel :: FilePath -> IO TypecheckResult
typecheckModel source = withWorkspace $ \cache work -> do
  quint <- quintExecutable work cache
  runTypecheck work quint 120 source

-- A zero exit alone does not guarantee that the next stage has usable inputs.
requireArtifacts :: FilePath -> Maybe [(String, String)] -> FilePath -> [String] -> [FilePath] -> IO ()
requireArtifacts work environment command args paths = do
  output <- requireSuccess work environment 90 command args
  forM_ paths $ \path -> do
    result <- tryIOError $ do
      -- Reject pipes and links before trying to read even one byte.
      status <- getSymbolicLinkStatus path
      unless (isRegularFile status) $ fail "expected a regular file"
      resolved <- canonicalizePath path
      root <- canonicalizePath work
      unless (resolved == root </> makeRelative work path) $
        fail "expected the workspace path without redirected directories"
      first <- withBinaryFile path ReadMode $ \handle -> BS.hGet handle 1
      when (BS.null first) $ fail "empty file"
    case result of
      Right () -> pure ()
      Left err -> do
        let reason = if isDoesNotExistError err then "missing file" else displayException err
        fail $ unwords (command : args) ++ " exited successfully but " ++ path ++
          " is invalid: " ++ reason ++ "\n" ++ BS.unpack output

-- | The callback owns the lifetime of the compiled TLA module and its tools.
withCompiledModel :: FilePath -> (Model -> IO a) -> IO a
withCompiledModel source action = do
  model <- canonicalizePath source
  withWorkspace $ \cache work -> do
    version <- requireSuccess work Nothing 15 "java" ["--version"]
    case words (BS.unpack version) of
      (_ : v : _) | takeWhile (/= '.') v == "21" -> pure ()
      _ -> ioError . userError $ "Expected Java 21, found: " ++ BS.unpack version
    quint <- quintExecutable work cache
    bundle <- asset work cache "apalache.tgz"
      "https://github.com/apalache-mc/apalache/releases/download/v0.62.4/apalache.tgz"
      "8ac8488422c30d552735bae11b92a2d014d8e02e8608702acc08f9a2d8a9abb2"
    let dist = work </> "apalache-dist-0.62.4"
        jar = dist </> "apalache/lib/apalache.jar"
        tla = work </> takeBaseName model <.> "tla"
    createDirectory dist
    requireArtifacts work Nothing "tar" ["-xzf", bundle, "-C", dist] [jar]
    inherited <- getEnvironment
    -- Deno and Apalache also create files outside QUINT_HOME by default.
    -- Keep their runtime cache and SANY directories private to this compile.
    let environment = ("QUINT_HOME", work) : ("APALACHE_JAR", jar) : ("TMPDIR", work) :
          filter ((`notElem` ["QUINT_HOME", "APALACHE_JAR", "TMPDIR"]) . fst) inherited
    withEndpoint $ \endpoint -> do
      requireArtifacts work (Just environment) quint
        ["compile", model, "--target=tlaplus", "--out=" ++ tla,
         "--apalache-version=0.62.4", "--server-endpoint=" ++ endpoint]
        [tla, jar]
      action (Model work endpoint tla jar)

readCoverage :: BS.ByteString -> Maybe Coverage
readCoverage = listToMaybe . mapMaybe (parse . words . BS.unpack) . reverse . BS.lines
  where
    parse [g,"states","generated,",d,"distinct","states","found,",q,"states","left","on","queue."] =
      Coverage <$> readMaybe g <*> readMaybe d <*> readMaybe q
    parse _ = Nothing

runCheck :: Model -> Check -> IO Result
runCheck model check = withPrivateDirectory (modelWorkspace model) "tlc" $ \work -> do
  let cfg = work </> "check.cfg"
      trace = work </> "trace.json"
  writeFile cfg $ unlines ["INIT " ++ initialState check, "NEXT " ++ nextStep check,
                           "INVARIANTS " ++ unwords (invariants check)]
  (code, output) <- runLogged work Nothing 90 "java" $
    ["-XX:+UseParallelGC", "-Xmx512m", "-Djava.io.tmpdir=" ++ work, "-cp", jarPath model, "tlc2.TLC"] ++
    tlcFlags check ++ ["-config", cfg, "-dumpTrace", "json", trace, tlaPath model]
  let context err = ioeSetLocation err $
        "TLC trace (" ++ show code ++ ")\n" ++ BS.unpack output ++ "\n" ++ ioeGetLocation err
  contents <- modifyIOError context (readTrace trace)
  pure (Result code output (readCoverage output) contents)

-- Only absence at inspection counts as a missing trace. Once a regular
-- file has been observed, even its disappearance is a read failure.
readTrace :: FilePath -> IO (Maybe BS.ByteString)
readTrace path = do
  entry <- tryIOError (getSymbolicLinkStatus path)
  case entry of
    Left err | isDoesNotExistError err -> pure Nothing
             | otherwise -> ioError err
    Right status
      | isRegularFile status -> Just <$> BS.readFile path
      | otherwise -> ioError (ioeSetFileName (userError "expected regular TLC trace file") path)
