module Main (main) where

import qualified Data.ByteString as BS
import GHC.IO.Encoding (setFileSystemEncoding, setForeignEncoding)
import System.Environment (getArgs)
import System.Exit (die)
import System.IO (hSetEncoding, stderr, utf8)
import Verification.Quint (TypecheckResult(..), typecheckModel)

main :: IO ()
main = do
  setFileSystemEncoding utf8
  setForeignEncoding utf8
  hSetEncoding stderr utf8
  args <- getArgs
  case args of
    [source] -> do
      result <- typecheckModel source
      BS.hPut stderr (typecheckDiagnostics result)
      BS.putStr (typedJSON result)
    _ -> die "Usage: quint-typecheck MODEL.qnt"
