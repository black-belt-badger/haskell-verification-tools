-- CLI adapter for check-archive-reads. The caller owns digest and reference.
module Main (main) where

import Control.Monad (unless, void)
import Data.List (isPrefixOf)
import System.Environment (getArgs, getEnv)
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory)
import System.Process (readProcess)
import Verification.Archive.Source

main :: IO ()
main = do
  args <- getArgs
  case args of
    ["--check-source", root, top, inventory, candidate, destination] -> do
      paths <- lines <$> readFile inventory
      againstSource SecEdgar root top paths candidate >>= void . stageArchive destination
    [candidate, digest, destination] ->
      withSystemTempDirectory "edgar-review." $ \work -> do
        let copy = work </> "candidate.tar.gz"
        copyArchive SecEdgar candidate copy
        actual <- readProcess "sha256sum" ["--", copy] ""
        unless ((digest ++ " ") `isPrefixOf` actual) $
          fail "Archive SHA-256 does not match the recorded digest"
        reference <- getEnv "SOURCE_ARCHIVE_REFERENCE"
        againstReference SecEdgar reference copy >>= void . stageArchive destination
    _ -> fail "expected a source manifest or private-copy verification arguments"
