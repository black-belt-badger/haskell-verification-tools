{-# LANGUAGE OverloadedStrings #-}
module Main where

import Control.Monad (forM_, unless, when)
import Data.Aeson (Object, Value(..), eitherDecodeStrict, withObject, (.:))
import qualified Data.Aeson.KeyMap as KM
import Data.Aeson.Types (Parser, parseEither)
import qualified Data.ByteString.Char8 as B
import System.Environment (getArgs)
import System.Exit (ExitCode(..))
import System.Process (env, proc)
import Verification.Process.Interactive

main :: IO ()
main = do
  [host, demo] <- getArgs
  forM_ ["-N1", "-N4"] $ \cap ->
    forM_ ["nov", "jul"] $ \profile ->
      forM_ [True, False] $ \stop -> hekate host cap profile stop
  sec demo

-- Decode the whole line. A prefix or suffix from a diagnostic on stdout
-- must fail even when the expected ID and payload appear in the line.
reply :: (Value -> Object -> Parser a) -> B.ByteString -> IO a
reply check line = either (fail . ("invalid Hekate reply: " ++)) pure $
  eitherDecodeStrict line >>= parseEither (withObject "reply" $ \obj -> do
    version <- obj .: "jsonrpc"
    unless (version == String "2.0" && not (KM.member "error" obj)) $
      fail "expected a JSON-RPC success"
    ident <- obj .: "id"
    result <- obj .: "result"
    check ident result)

-- Representative cases from packaging/consumer/cancel_metadata.py. Keep
-- these fixed messages and Hekate's readiness/barrier rules in the consumer.
hekate :: FilePath -> String -> String -> Bool -> IO ()
hekate host cap profile stop = do
  let target = if stop then "active" else "other"
      label = unwords ["Hekate", cap, profile, B.unpack target]
      meta = if profile == "nov" then "" else
        "\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\",\"io.modelcontextprotocol/clientCapabilities\":{}}"
      call ident step = "{\"jsonrpc\":\"2.0\",\"id\":" <> ident
        <> ",\"method\":\"tools/call\",\"params\":{\"name\":\"review\",\"arguments\":{\"step\":\""
        <> step <> "\"}" <> (if B.null meta then "" else "," <> meta) <> "}}"
  (code, (out, err)) <- withChild 5000000 (proc host [profile, "+RTS", cap]) $ \p -> do
    let send = B.hPutStrLn (childInput p)
        receive check = B.hGetLine (childOutput p) >>= reply check
    when (profile == "nov") $ do
      send "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{},\"clientInfo\":{\"name\":\"worker\",\"version\":\"1\"}}}"
      receive $ \ident result -> do
        version <- result .: "protocolVersion"
        unless (ident == Number 1 && version == String "2025-11-25") (fail "initialize")
      send "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\",\"params\":{}}"
    send (call "\"active\"" "work")
    marker <- B.hGetLine (childError p)
    unless (marker == "waiting") (fail (label ++ show marker))
    send ("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/cancelled\",\"params\":{\"requestId\":\""
          <> target <> "\",\"reason\":\"stop\"}}")
    send ("{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\",\"params\":{" <> meta <> "}}")
    receive $ \ident result -> do
      [tool] <- result .: "tools"
      name <- tool .: "name"
      unless (ident == Number 2 && name == String "review") (fail "listing barrier")
    communicate p (call "3" "release" <> "\n")
  let content ident result = do
        [item] <- result .: "content"
        text <- item .: "text"
        pure (ident, text)
  replies <- mapM (reply content) (B.lines out)
  let expected = if stop then err == "interrupted\neffects=0\n" && length replies == 1
                 else err == "effects=1\n" && length replies == 2 &&
                      elem (String "active", String "applied") replies
  unless (code == ExitSuccess && expected && elem (Number 3, String "resumed") replies &&
          B.isSuffixOf "\n" out) $
    fail (label ++ show (code, out, err))
  putStrLn (label ++ " passed")

-- Only the redirected part of ci/terminal_smoke.py. Supply an explicit,
-- minimal environment so the configuration failures remain offline.
sec :: FilePath -> IO ()
sec demo = do
  let run args extra check = do
        let spec = (proc demo args) { env = Just (("LANG","C.UTF-8") : extra) }
        result <- withChild 5000000 spec (\p -> communicate p "")
        unless (check result) $ fail (show (args, result))
      rejected cik extra diagnostic = run ["--live", cik] extra $ \(code, (out, err)) ->
        code == ExitFailure 1 && B.null out && diagnostic `B.isInfixOf` err
  run ["--help"] [] $ \(code, (out, err)) ->
    code == ExitSuccess && "--summary" `B.isInfixOf` out && B.null err
  run ["--summary"] [] (== (ExitSuccess,
    ("10-K 2025-11-14 0000829224-25-000114\n10-K 2024-11-20 0000829224-24-000057\n", "")))
  rejected "invalid" [] "Expected a numeric CIK"
  rejected "829224" [] "Set SEC_USER_AGENT"
  rejected "829224" [("SEC_USER_AGENT"," ")] "Invalid SEC client configuration"
  putStrLn "SEC/EDGAR help, exact summary and three configuration failures passed"
