{-# LANGUAGE CApiFFI #-}
{-# LANGUAGE CPP #-}

module Atomic (withDestinationLock, publishTree) where

#if defined(linux_HOST_OS)
import Control.Exception (bracket)
import Data.Bits ((.|.))
import Foreign.C.Error (throwErrnoIfMinus1_)
import Foreign.C.String (CString)
import Foreign.C.Types (CInt(..), CUInt(..))
import GHC.Foreign (withCString)
import GHC.IO.Encoding (getFileSystemEncoding)
import System.Posix.IO (OpenFileFlags(cloexec), OpenMode(ReadOnly), closeFd, defaultFileFlags, openFd)
import System.Posix.Types (Fd(..))
#endif

withDestinationLock :: Bool -> FilePath -> IO a -> IO a
#if defined(linux_HOST_OS)
withDestinationLock updating parent action =
  bracket (openFd parent ReadOnly defaultFileFlags {cloexec = True}) closeFd $ \(Fd fd) -> do
    let mode = if updating then lockExclusive else lockShared
    throwErrnoIfMinus1_ "lock artifact destination parent" (flock fd (mode .|. lockNoWait))
    action

foreign import ccall unsafe "flock" flock :: CInt -> CInt -> IO CInt
foreign import capi "sys/file.h value LOCK_EX" lockExclusive :: CInt
foreign import capi "sys/file.h value LOCK_SH" lockShared :: CInt
foreign import capi "sys/file.h value LOCK_NB" lockNoWait :: CInt
#else
withDestinationLock _ _ _ = fail "Artifact destination locking requires Linux"
#endif

-- Swap the complete candidate with the previous destination in one operation.
publishTree :: Bool -> FilePath -> FilePath -> IO ()
#if defined(linux_HOST_OS)
publishTree replacing source target = do
  encoding <- getFileSystemEncoding
  let flags = if replacing then renameExchange else renameNoReplace
  withCString encoding source $ \from ->
    withCString encoding target $ \to ->
      throwErrnoIfMinus1_ "publish artifact tree" (renameAt2 atCurrentDirectory from atCurrentDirectory to flags)

foreign import ccall unsafe "renameat2"
  renameAt2 :: CInt -> CString -> CInt -> CString -> CUInt -> IO CInt

foreign import capi "fcntl.h value AT_FDCWD" atCurrentDirectory :: CInt
foreign import capi "linux/fs.h value RENAME_NOREPLACE" renameNoReplace :: CUInt
foreign import capi "linux/fs.h value RENAME_EXCHANGE" renameExchange :: CUInt
#else
publishTree _ _ _ = fail "Atomic artifact publication requires Linux"
#endif
