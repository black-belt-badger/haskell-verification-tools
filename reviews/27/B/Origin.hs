{-# LANGUAGE TypeApplications #-}
import Verification.Cabal.Plan
import Verification.Cabal.Origin
import qualified Data.ByteString.Char8 as B
import Control.Exception
import System.Directory
import System.FilePath
import System.Posix.Files
main = do
  dir <- getCurrentDirectory
  let path = dir </> replicate 300 'p'
      doc = "{\"cabal-version\":\"3.16.1.0\",\"compiler-id\":\"ghc-9.10.3\",\"compiler-abi\":\"abcd\",\"arch\":\"x86_64\",\"os\":\"linux\",\"install-plan\":[{\"type\":\"configured\",\"style\":\"local\",\"id\":\"test\",\"pkg-name\":\"test\",\"pkg-version\":\"1\",\"pkg-src\":{\"type\":\"local\",\"path\":" ++ show path ++ "},\"component-name\":\"lib\",\"depends\":[],\"exe-depends\":[]}]}"
      run label act = putStrLn label >> try @IOException act >>= either (putStrLn . displayException) print
  (u,_) <- either fail pure (decodePlan (B.pack doc) >>= \p -> select p "test" "lib")
  run "stat" (isDirectory <$> getFileStatus path)
  run "verifyOrigin" (verifyOrigin u "1" (FromCheckout path))
