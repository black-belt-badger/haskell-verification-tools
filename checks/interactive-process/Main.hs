{-# LANGUAGE OverloadedStrings #-}
module Main where

import Control.Monad (forM_, unless, when)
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
      expect parts line = unless (all (`B.isInfixOf` line) parts) (fail (label ++ show line))
  (code, (out, err)) <- withChild 5000000 (proc host [profile, "+RTS", cap]) $ \p -> do
    let send = B.hPutStrLn (childInput p)
        reply = B.hGetLine (childOutput p)
    when (profile == "nov") $ do
      send "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{},\"clientInfo\":{\"name\":\"worker\",\"version\":\"1\"}}}"
      reply >>= expect ["\"id\":1,", "\"protocolVersion\":\"2025-11-25\""]
      send "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\",\"params\":{}}"
    send (call "\"active\"" "work")
    marker <- B.hGetLine (childError p)
    unless (marker == "waiting") (fail (label ++ show marker))
    send ("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/cancelled\",\"params\":{\"requestId\":\""
          <> target <> "\",\"reason\":\"stop\"}}")
    send ("{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\",\"params\":{" <> meta <> "}}")
    reply >>= expect ["\"id\":2,", "\"tools\":[", "\"name\":\"review\""]
    communicate p (call "3" "release" <> "\n")
  let replies = B.lines out
      has ident text = any (\line -> B.isPrefixOf ("{\"id\":" <> ident <> ",") line &&
                            B.isInfixOf ("\"text\":\"" <> text <> "\"") line) replies
      expected = if stop then err == "interrupted\neffects=0\n" && length replies == 1
                 else err == "effects=1\n" && length replies == 2 && has "\"active\"" "applied"
  unless (code == ExitSuccess && expected && has "3" "resumed") $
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
