-- Adapter for the unchanged parity cases.
module SourceArchive (againstSource, fileNames, stageArchive) where

import System.Environment (getProgName)
import qualified Verification.Archive.Source as Source
import Verification.Archive.Source (Archive, fileNames, stageArchive)

againstSource :: FilePath -> FilePath -> [FilePath] -> FilePath -> IO Archive
againstSource root top paths candidate = do
  name <- getProgName
  let policy = if name == "sec-edgar" then Source.SecEdgar else Source.Ollama
  Source.againstSource policy root top paths candidate
