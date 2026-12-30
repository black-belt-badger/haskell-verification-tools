{-# LANGUAGE TypeApplications #-}
import Control.Exception
import qualified Data.ByteString as B
import System.Directory
import System.IO
import Control.Monad
main = do
  let primary = fail "primary" :: IO ()
      secondary = fail "secondary" :: IO ()
      run label act = putStrLn label >> try @SomeException act >>= either (putStrLn . displayException) print
  run "finally" (primary `finally` secondary)
  run "bracket" (bracket (pure ()) (const secondary) (const primary))
  run "directory stat error" (doesDirectoryExist (replicate 300 'p'))
  run "directory stat control" (getPermissions (replicate 300 'p'))
  B.writeFile "bad-ledger" (B.pack [97,10,255])
  run "lazy ledger" (readFile "bad-ledger" >>= evaluate . length)
