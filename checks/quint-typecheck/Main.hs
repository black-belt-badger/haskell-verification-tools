module Main (main) where

import qualified Data.ByteString as BS
import System.Environment (getArgs)
import System.Exit (die)
import System.IO (stderr)
import Verification.Quint (TypecheckResult(..), typecheckModel)

main :: IO ()
main = do
  args <- getArgs
  case args of
    [source] -> do
      result <- typecheckModel source
      BS.hPut stderr (typecheckDiagnostics result)
      BS.putStr (typedJSON result)
    _ -> die "Usage: quint-typecheck MODEL.qnt"
