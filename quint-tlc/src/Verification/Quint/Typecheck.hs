{-# LANGUAGE OverloadedStrings #-}

module Verification.Quint.Typecheck (TypecheckResult(..), runTypecheck) where

import Control.Monad (unless, void, when)
import Data.Aeson (Object, Value, eitherDecodeStrict', withObject, (.:), (.:!))
import Data.Aeson.Decoding.ByteString (bsToTokens)
import Data.Aeson.Decoding.Tokens
import qualified Data.Aeson.KeyMap as KM
import Data.Aeson.Types (Parser, parseEither, parseMaybe)
import qualified Data.ByteString.Char8 as BS
import Data.Maybe (fromMaybe, maybeToList)
import System.Directory (doesPathExist)
import System.Environment (getEnvironment)
import System.Exit (ExitCode(..))
import System.FilePath ((</>))
import System.IO.Error (ioeGetLocation, ioeSetLocation, isDoesNotExistError, modifyIOError, tryIOError)
import System.Posix.Files (getSymbolicLinkStatus, isRegularFile)
import Verification.Quint.Process (runLoggedIn)

data TypecheckResult = TypecheckResult
  { typedJSON :: BS.ByteString
  , typecheckDiagnostics :: BS.ByteString
  } deriving (Eq, Show)

-- Aeson decodes key escapes in the token stream, but constructing a Value
-- discards duplicate names. Track keys separately for each object first.
decodeUnique :: BS.ByteString -> Either String Value
decodeUnique bytes = do
  _ <- walk (bsToTokens bytes)
  eitherDecodeStrict' bytes
  where
    walk :: Tokens k String -> Either String k
    walk (TkLit _ k) = Right k
    walk (TkNumber _ k) = Right k
    walk (TkText _ k) = Right k
    walk (TkErr err) = Left err
    walk (TkArrayOpen items) = array items
    walk (TkRecordOpen fields) = object KM.empty fields

    array (TkArrayEnd k) = Right k
    array (TkArrayErr err) = Left err
    array (TkItem item) = walk item >>= array

    object _ (TkRecordEnd k) = Right k
    object _ (TkRecordErr err) = Left err
    object seen (TkPair key item)
      | KM.member key seen = Left ("duplicate JSON key " ++ show key)
      | otherwise = walk item >>= object (KM.insert key () seen)

-- Quint 0.35.1 writes errors to --out even when stderr is empty. Check
-- the envelope, leaving declarations and inferred types to the consumer.
validate :: Value -> Parser ()
validate = withObject "Quint output" $ \obj -> do
  -- Decode independently so a malformed field cannot hide its neighbours.
  let summary = either pure maybeToList (parseEither (.:! "message") obj)
      records = parseEither (.: "errors") obj :: Either String [Value]
      problems = summary ++ either pure (zipWith describe [0 :: Int ..]) records
  unless (null problems) $ fail (unlines problems)
  stage <- obj .: "stage" :: Parser String
  unless (stage == "typechecking") $ fail ("unexpected Quint stage: " ++ stage)
  modules <- obj .: "modules" :: Parser [Object]
  when (null modules) $ fail "no Quint modules"
  mapM_ checkModule modules
  mapM_ (\key -> void (obj .: key :: Parser Object)) ["table", "types", "effects"]
  where
    describe index record = case parseEither explain record of
      Left reason -> "errors[" ++ show index ++ "]: " ++ reason
      Right explanation -> explanation
    explain = withObject "Quint error" $ \err -> do
      reason <- err .: "explanation"
      pure (fromMaybe "" (parseMaybe location err) ++ reason)
    -- Keep the explanation even for diagnostics without a source span.
    location err = do
      loc:_ <- err .: "locs" :: Parser [Object]
      file <- loc .: "source"
      start <- loc .: "start"
      line <- start .: "line" :: Parser Int
      col <- start .: "col" :: Parser Int
      pure (file ++ ":" ++ show (line + 1) ++ ":" ++ show (col + 1) ++ ": ")
    checkModule m = do
      name <- m .: "name" :: Parser String
      when (null name) $ fail "empty Quint module name"
      void (m .: "declarations" :: Parser [Object])

-- Only the public wrapper chooses the verified executable and the deadline.
runTypecheck :: FilePath -> FilePath -> Int -> FilePath -> IO TypecheckResult
runTypecheck work quint seconds source = do
  let output = work </> "typed.json"
      -- The pinned CLI does not accept a positional argument after --.
      input = case source of
        '-':_ -> "." </> source
        _ -> source
  stale <- doesPathExist output
  when stale $ fail "pre-existing Quint typecheck output"
  inherited <- getEnvironment
  -- The standalone runtime also needs an absolute, private temporary
  -- directory for its own generated files, even if TMPDIR was relative.
  let environment = ("QUINT_HOME", work) : ("TMPDIR", work) :
        filter ((`notElem` ["QUINT_HOME", "TMPDIR", "APALACHE_JAR"]) . fst) inherited
  (code, logBytes) <- runLoggedIn work Nothing (Just environment) seconds quint
    ["typecheck", "--out", output, input]
  let context reason = "quint typecheck " ++ source ++ " (" ++ show code ++ "): "
                       ++ reason ++ "\n" ++ BS.unpack logBytes
      reject reason = fail (context reason)
      annotate err = ioeSetLocation err (context (ioeGetLocation err))
  entry <- tryIOError (getSymbolicLinkStatus output)
  status <- case entry of
    Left err | isDoesNotExistError err -> reject "missing Quint typecheck output"
             | otherwise -> ioError (annotate err)
    Right found -> pure found
  unless (isRegularFile status) $ reject "expected regular Quint typecheck output"
  bytes <- modifyIOError annotate (BS.readFile output)
  case decodeUnique bytes >>= parseEither validate of
    Left reason -> reject ("invalid Quint output: " ++ reason)
    Right () | code /= ExitSuccess -> reject "command failed despite valid output"
             | otherwise -> pure (TypecheckResult bytes logBytes)
