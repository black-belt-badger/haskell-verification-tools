{-# LANGUAGE OverloadedStrings #-}

module Verification.Quint.Typecheck (TypecheckResult(..), runTypecheck) where

import Control.Monad (unless, void, when)
import Data.Aeson (Object, Value, eitherDecodeStrict', withObject, (.:), (.:!))
import Data.Aeson.Types (Parser, parseEither, parseMaybe)
import qualified Data.ByteString.Char8 as BS
import Data.Maybe (fromMaybe, maybeToList)
import System.Directory (doesPathExist)
import System.Environment (getEnvironment)
import System.Exit (ExitCode(..))
import System.FilePath ((</>))
import System.Posix.Files (getSymbolicLinkStatus, isRegularFile)
import Verification.Quint.Process (runLoggedIn)

data TypecheckResult = TypecheckResult
  { typedJSON :: BS.ByteString
  , typecheckDiagnostics :: BS.ByteString
  } deriving (Eq, Show)

-- Quint 0.35.1 writes errors to --out even when stderr is empty. Check
-- the envelope, leaving declarations and inferred types to the consumer.
validate :: Value -> Parser ()
validate = withObject "Quint output" $ \obj -> do
  message <- obj .:! "message" :: Parser (Maybe String)
  errors <- obj .: "errors" :: Parser [Object]
  explanations <- traverse explain errors
  let problems = maybeToList message ++ explanations
  unless (null problems) $ fail (unlines problems)
  stage <- obj .: "stage" :: Parser String
  unless (stage == "typechecking") $ fail ("unexpected Quint stage: " ++ stage)
  modules <- obj .: "modules" :: Parser [Object]
  when (null modules) $ fail "no Quint modules"
  mapM_ checkModule modules
  mapM_ (\key -> void (obj .: key :: Parser Object)) ["table", "types", "effects"]
  where
    explain err = do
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
  let reject reason = fail $ "quint typecheck " ++ source ++ " (" ++ show code ++ "): "
                            ++ reason ++ "\n" ++ BS.unpack logBytes
  exists <- doesPathExist output
  unless exists $ reject "missing Quint typecheck output"
  status <- getSymbolicLinkStatus output
  unless (isRegularFile status) $ reject "expected regular Quint typecheck output"
  bytes <- BS.readFile output
  case eitherDecodeStrict' bytes >>= parseEither validate of
    Left reason -> reject ("invalid Quint output: " ++ reason)
    Right () | code /= ExitSuccess -> reject "command failed despite valid output"
             | otherwise -> pure (TypecheckResult bytes logBytes)
