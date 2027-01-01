-- Adapted from the MIT-licensed SEC/EDGAR and Ollama archive reviewers.
-- See LICENSE and README.md for the pinned source references.
module Verification.Archive.Source
  ( Policy(..), Archive, againstSource, againstReference, fileNames
  , readStackDistribution, stageArchive, copyArchive
  ) where

import qualified Codec.Compression.Zlib.Internal as Zlib
import Control.Exception (bracket, bracketOnError, finally)
import Control.Monad (forM_, unless, when)
import Data.Bits ((.&.))
import qualified Data.ByteString as Bytes
import qualified Data.ByteString.Char8 as Char8
import Data.Char (digitToInt)
import Data.List (isSuffixOf, unfoldr)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Foreign.C.Error (Errno (..), eAGAIN, eWOULDBLOCK)
import GHC.Conc (threadWaitRead)
import GHC.IO.Exception (ioe_errno)
import System.Directory (createDirectory, createDirectoryIfMissing, removeFile, removePathForcibly)
import System.FilePath.Posix ((</>), takeDirectory)
import System.IO (IOMode(ReadMode), hClose, openBinaryTempFile, withBinaryFile)
import System.IO.Error (catchIOError, isEOFError)
import System.Posix.Files (createLink, getFdStatus, getSymbolicLinkStatus, isNamedPipe, isRegularFile, setFileMode)
import System.Posix.IO (OpenFileFlags (cloexec, nonBlock), OpenMode (ReadOnly), closeFd, defaultFileFlags, openFd)
import qualified System.Posix.IO.ByteString as Posix
import System.Posix.Types (Fd)

-- | Source-package admission rules used by the two release families.
data Policy = SecEdgar | Ollama deriving (Eq, Show)

data Member = Directory | Regular Bool Bytes.ByteString

data Archive = Archive Policy (Map.Map FilePath Member)

againstReference :: Policy -> FilePath -> FilePath -> IO Archive
againstReference policy reference candidate = do
  Archive _ expected <- readArchive policy reference
  actual@(Archive _ members) <- readArchive policy candidate
  checkInventory (Map.keysSet expected) (Map.keysSet members)
  forM_ (Map.toList expected) $ \(name, wanted) ->
    case (wanted, Map.lookup name members) of
      (Directory, Just Directory) -> pure ()
      (Regular _ contents, Just (Regular _ bytes)) -> do
        require (Bytes.length contents == Bytes.length bytes) ("Archive member size differs: " ++ name)
        require (contents == bytes) ("Archive contents differ: " ++ name)
      _ -> fail ("Archive member type differs: " ++ name)
  pure actual

-- Stack and Cabal can differ in which ancestor directories they record.
-- Derive the permitted directories from the exact list of package files.
againstSource :: Policy -> FilePath -> FilePath -> [FilePath] -> FilePath -> IO Archive
againstSource policy root top paths candidate = do
  actual@(Archive _ members) <- readArchive policy candidate
  let expected = Set.fromList (map (top </>) paths)
      directories = Set.fromList (concatMap parents (Set.toList expected))
  checkInventory expected (Set.fromList (fileNames actual))
  forM_ (Map.toList members) $ \(name, member) ->
    case member of
      Directory -> require (Set.member name directories) ("Unexpected archive directory: " ++ name)
      Regular _ bytes -> do
        let source = root </> drop (length top + 1) name
        status <- getSymbolicLinkStatus source
        require (isRegularFile status) ("Expected regular source file: " ++ source)
        contents <- withBinaryFile source ReadMode $ \handle -> Bytes.hGet handle (Bytes.length bytes + 1)
        require (contents == bytes) ("Archive contents differ: " ++ name)
  pure actual

fileNames :: Archive -> [FilePath]
fileNames (Archive _ members) = [name | (name, Regular _ _) <- Map.toList members]

-- | Read a Stack source distribution using the bounded reader that
-- accepts both regular and executable package files.
readStackDistribution :: FilePath -> IO Archive
readStackDistribution = readArchive Ollama

-- | Create a new staging directory. The caller owns its parent and
-- keeps it quiescent. Delete this directory if writing or cancellation fails.
stageArchive :: FilePath -> Archive -> IO [FilePath]
stageArchive destination archive =
  bracketOnError (createDirectory destination) (const (removePathForcibly destination)) $
    \_ -> writeArchive destination archive

writeArchive :: FilePath -> Archive -> IO [FilePath]
writeArchive destination (Archive policy members) = do
  forM_ (Map.toList members) $ \(name, member) -> do
    let path = destination </> name
    case member of
      Directory -> createDirectoryIfMissing True path
      Regular executable bytes -> do
        createDirectoryIfMissing True (takeDirectory path)
        Bytes.writeFile path bytes
        when (policy == Ollama) $ setFileMode path (if executable then 0o755 else 0o644)
  pure (Map.keys members)

checkInventory :: Set.Set FilePath -> Set.Set FilePath -> IO ()
checkInventory expected actual = do
  let extra = Set.difference actual expected
      missing = Set.difference expected actual
  require (Set.null extra) ("Unexpected archive paths: " ++ show (Set.toList extra))
  require (Set.null missing) ("Missing archive paths: " ++ show (Set.toList missing))

compressedLimit :: Policy -> Int
compressedLimit SecEdgar = 33 * 1024 * 1024
compressedLimit Ollama = 8 * 1024 * 1024

maxExpandedBytes, maxMemberBytes, maxHeaders, ollamaFileLimit :: Int
maxExpandedBytes = 32 * 1024 * 1024
maxMemberBytes = 16 * 1024 * 1024
maxHeaders = 256
ollamaFileLimit = 128

diagnostic :: Policy -> String -> String -> String
diagnostic SecEdgar sec _ = sec
diagnostic Ollama _ ollama = ollama

withArchiveInput :: FilePath -> (Fd -> IO a) -> IO a
withArchiveInput path use = bracket (openFd path ReadOnly flags) closeFd $ \fd -> do
  -- On Linux a nonblocking FIFO can return EOF before the first writer
  -- connects. Wait for data or hangup before making the first read.
  status <- getFdStatus fd
  when (isNamedPipe status) (threadWaitRead fd)
  use fd
  where
    flags = defaultFileFlags {nonBlock = True, cloexec = True}

-- Use descriptor reads so the EOF probe cannot prefetch beyond one byte.
readCompressedChunk :: Policy -> Fd -> Int -> IO Bytes.ByteString
readCompressedChunk policy fd remaining = do
  let count = fromIntegral (min (32 * 1024) (remaining + 1))
      readChunk = catchIOError (Posix.fdRead fd count) $ \err ->
        if isEOFError err then pure Bytes.empty
        else if fmap Errno (ioe_errno err) `elem` [Just eAGAIN, Just eWOULDBLOCK]
          then threadWaitRead fd >> readChunk
          else ioError err
  chunk <- readChunk
  require (Bytes.length chunk <= remaining) (diagnostic policy "Oversized compressed archive" "Archive resource limit: compressed input exceeds 8 MiB")
  pure chunk

-- | Copy bounded compressed bytes for an independent digest check.
-- Publish only after EOF. An existing destination is left intact.
copyArchive :: Policy -> FilePath -> FilePath -> IO ()
copyArchive policy input destination =
  bracket (openBinaryTempFile (takeDirectory destination) ".archive-copy")
    (\(snapshot, handle) -> hClose handle `finally` removeFile snapshot) $ \(snapshot, target) -> do
      let copy source remaining = do
            chunk <- readCompressedChunk policy source remaining
            unless (Bytes.null chunk) $ do
              Bytes.hPut target chunk
              copy source (remaining - Bytes.length chunk)
      withArchiveInput input (\source -> copy source (compressedLimit policy))
        `finally` hClose target
      createLink snapshot destination

readArchive :: Policy -> FilePath -> IO Archive
readArchive policy path = withArchiveInput path $ \fd -> do
  let params = Zlib.defaultDecompressParams {Zlib.decompressAllMembers = True}
      invalid reason = fail ("Invalid gzip stream: " ++ path ++ ": " ++ reason)
      collect compressedRemaining expandedRemaining chunks stream = case stream of
        Zlib.DecompressInputRequired supply -> do
          chunk <- readCompressedChunk policy fd compressedRemaining
          supply chunk >>= collect (compressedRemaining - Bytes.length chunk) expandedRemaining chunks
        Zlib.DecompressOutputAvailable chunk next -> do
          let size = Bytes.length chunk
          require (size <= expandedRemaining) (diagnostic policy "Oversized TAR archive" "Archive resource limit: expanded TAR exceeds 32 MiB")
          -- A small gzip member can return a slice of a much larger inflater
          -- buffer. Keep only the produced bytes, even across many members.
          let retained = Bytes.copy chunk
          retained `seq` (next >>= collect compressedRemaining (expandedRemaining - size) (retained : chunks))
        Zlib.DecompressStreamEnd unused
          | Bytes.null unused -> pure (Bytes.concat (reverse chunks))
          | otherwise -> invalid "data after the last gzip member"
        Zlib.DecompressStreamError err -> invalid (show err)
  -- Require gzip framing and check every trailer before interpreting tar.
  bytes <- collect (compressedLimit policy) maxExpandedBytes [] (Zlib.decompressIO Zlib.gzipFormat params)
  either fail pure (readTar policy bytes)

readTar :: Policy -> Bytes.ByteString -> Either String Archive
readTar policy = go ollamaFileLimit Map.empty
  where
    -- Each accepted header inserts one distinct member. End markers and
    -- zero padding consume the expanded-byte budget, but no header slots.
    go filesRemaining members bytes = do
      let (header, rest) = Bytes.splitAt 512 bytes
      ensure (Bytes.length header == 512) "Missing or incomplete TAR end marker or header"
      if zero header
        then do
          ensure (Bytes.length rest >= 512 && zero (Bytes.take 512 rest)) "Missing or damaged TAR end marker"
          ensure (zero rest) "Unexpected data after TAR end marker"
          ensure (Bytes.length rest `mod` 512 == 0) "Incomplete padding block after TAR end marker"
          ensure (not (Map.null members)) "Empty TAR archive"
          forM_ (Map.keys members) $ \name ->
            forM_ (parents name) $ \parent ->
              case Map.lookup parent members of
                Just (Regular _ _) -> Left ("Regular archive member is a parent path: " ++ parent)
                _ -> Right ()
          pure (Archive policy members)
        else do
          let field offset width = Bytes.take width (Bytes.drop offset header)
              kind = Bytes.index header 156
              directory = kind == 53
          ensure (Map.size members < maxHeaders)
            (diagnostic policy "Too many TAR archive members" "Archive resource limit: more than 256 TAR member headers")
          claimed <- octal "checksum" (field 148 8)
          let checksum = Bytes.foldl' (\total byte -> total + fromIntegral byte) (8 * 32)
                (field 0 148 <> Bytes.drop 156 header)
          ensure (claimed == checksum) "Invalid TAR header checksum"
          forM_ [("uid", 108, 8), ("gid", 116, 8), ("mtime", 136, 12)] $ \(label, offset, width) ->
            validateMetadata label (field offset width)
          ensure (kind == 0 || kind == 48 || directory) ("Unexpected TAR member typeflag: " ++ show kind)
          ensure (policy == SecEdgar || directory || filesRemaining > 0)
            "Archive resource limit: more than 128 regular TAR files"
          name <- memberPath directory header
          ensure (Map.notMember name members) ("Duplicate archive path: " ++ name)
          mode <- octal "mode" (field 100 8)
          validateMode policy name directory mode
          size <- octal "member size" (field 124 12)
          ensure (size <= toInteger maxMemberBytes) (diagnostic policy "Oversized TAR member" "Archive resource limit: TAR member exceeds 16 MiB")
          ensure (not directory || size == 0) "TAR directory has data"
          let padded = 512 * ((fromIntegral size + 511) `div` 512)
              (payload, remaining) = Bytes.splitAt padded rest
              (contents, padding) = Bytes.splitAt (fromIntegral size) payload
          ensure (Bytes.length payload == padded) "Truncated TAR member payload"
          ensure (zero padding) "Nonzero TAR member padding"
          let member = if directory then Directory else Regular (mode .&. 0o100 /= 0) contents
              remainingFiles = if directory then filesRemaining else filesRemaining - 1
          go remainingFiles (Map.insert name member members) remaining

memberPath :: Bool -> Bytes.ByteString -> Either String FilePath
memberPath directory header = do
  let field offset width = Char8.unpack (Bytes.take width (Bytes.drop offset header))
      magic = field 257 8
  ensure (magic `elem` ["ustar\0\&00", "ustar  \0", replicate 8 '\0']) "Unsupported TAR header format"
  raw <- terminated (field 0 100)
  prefix <- if magic == "ustar\0\&00" then terminated (field 345 155) else pure ""
  let path = if null prefix then raw else prefix ++ "/" ++ raw
      name = if directory && "/" `isSuffixOf` path then take (length path - 1) path else path
      components = unfoldr split (Just name)
  ensure (not (null raw) && all valid components) ("Unsafe archive path: " ++ show path)
  pure name
  where
    terminated field =
      let (name, padding) = break (== '\0') field
      in name <$ ensure (all (== '\0') padding) "Nonzero TAR path padding"
    split Nothing = Nothing
    split (Just path) = case break (== '/') path of
      (name, '/' : rest) -> Just (name, Just rest)
      (name, _) -> Just (name, Nothing)
    valid part = part `notElem` ["", ".", ".."]
      && all (\ch -> ch >= ' ' && ch <= '~' && ch `notElem` "\\:") part

octal :: String -> Bytes.ByteString -> Either String Integer
octal field bytes = do
  let (digits, padding) = span (\ch -> ch >= '0' && ch <= '7') (dropWhile (== ' ') (Char8.unpack bytes))
  ensure (not (null digits) && not (null padding) && all (`elem` " \0") padding)
    ("Invalid TAR octal " ++ field)
  pure (List.foldl' (\n digit -> n * 8 + toInteger (digitToInt digit)) 0 digits)

validateMode :: Policy -> FilePath -> Bool -> Integer -> Either String ()
validateMode SecEdgar name directory mode =
  ensure (mode <= 0o777 && if directory then mode .&. 0o500 == 0o500
          else mode .&. 0o400 == 0o400 && mode .&. 0o111 == 0)
    ("Nonportable TAR mode: " ++ name)
validateMode Ollama name directory mode = do
  ensure (mode <= 0o777) ("Invalid archive permissions: nonportable mode bits: " ++ name)
  let required = if directory then 0o500 else 0o400
      reason = if directory then "directory needs owner read and search: " else "file needs owner read: "
  ensure (mode .&. required == required) ("Invalid archive permissions: " ++ reason ++ name)

-- These header numbers are ignored when staging. Accept blank fields and
-- GNU base-256 metadata, while validating the ordinary octal representation.
validateMetadata :: String -> Bytes.ByteString -> Either String ()
validateMetadata label bytes
  | Bytes.all (`elem` [0, 32]) bytes = pure ()
  | Bytes.take 1 bytes `elem` map Bytes.singleton [128, 255] = pure ()
  | otherwise = () <$ octal label bytes

parents :: FilePath -> [FilePath]
parents = takeWhile (/= ".") . iterate takeDirectory . takeDirectory

zero :: Bytes.ByteString -> Bool
zero = Bytes.all (== 0)

ensure :: Bool -> String -> Either String ()
ensure ok message = unless ok (Left message)

require :: Bool -> String -> IO ()
require ok message = unless ok (fail message)
