module Main (main) where

import Control.Exception (try, IOException)
import Control.Monad (unless)
import GitHub (collect, queryGitHub)
import Report (json, markdown)
import System.Environment (getArgs)
import System.Exit (die)
import System.IO (readFile')
import System.Timeout (timeout)

main :: IO ()
main = do
  args <- getArgs
  case args of
    [url] -> run url markdown Nothing
    ["--json",url] -> run url json Nothing
    ["--check",path,url] -> run url markdown (Just path)
    _ -> die "Usage: rollout-summary [--json | --check FILE] TRACKER_URL"
  where
    run url render check = do
      outcome <- timeout 180000000 (tryIO (collect queryGitHub url))
      case outcome of
        Just (Right (Right report)) -> case check of
          Nothing -> putStr (render report)
          Just path -> do
            old <- readFile' path
            unless (old == render report) $ die "Stale rollout summary"
        Just (Right (Left err)) -> die ("Incomplete report: " ++ err)
        _ -> die "Incomplete report. Check public visibility, GitHub access and pagination."

tryIO :: IO a -> IO (Either IOException a)
tryIO = try
