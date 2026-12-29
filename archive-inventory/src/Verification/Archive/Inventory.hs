-- | Compare bounded, decoded observations. The caller owns the archive
-- reader, inventory selection, ledger format, mode semantics and extraction.
module Verification.Archive.Inventory
  ( SHA256, sha256, parseSHA256, checkDigest
  , Expected(..), Member(..), Problem(..), Reason(..)
  , validPath, compareInventory, renderReport
  ) where

import qualified Crypto.Hash.SHA256 as SHA
import qualified Data.ByteString as B
import qualified Data.ByteString.Builder as Builder
import qualified Data.ByteString.Char8 as C
import qualified Data.ByteString.Lazy as Lazy
import Data.Char (GeneralCategory(Surrogate), generalCategory, isControl, isHexDigit, toLower)
import Data.List (sort)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import System.FilePath.Posix (takeDirectory)

-- | Canonical lowercase hex. The constructor is private so malformed ledger
-- values cannot silently become an expected digest.
newtype SHA256 = SHA256 B.ByteString deriving (Eq, Ord)

instance Show SHA256 where
  show (SHA256 hex) = C.unpack hex

-- | Hash the exact bytes supplied, including any compression or line endings.
sha256 :: B.ByteString -> SHA256
sha256 = SHA256 . Lazy.toStrict . Builder.toLazyByteString . Builder.byteStringHex . SHA.hash

-- | Accept exactly 64 ASCII hex digits, without a filename or whitespace.
parseSHA256 :: String -> Maybe SHA256
parseSHA256 hex
  | length hex == 64 && all isHexDigit hex = Just (SHA256 (C.pack (map toLower hex)))
  | otherwise = Nothing

-- | Full path including the package prefix, digest of the intended source,
-- and optionally a required executable flag.
data Expected = Expected FilePath !SHA256 (Maybe Bool) deriving (Eq, Show)

-- | Pass one observation per header, before any deduplication. Use the
-- archived mode to compute the flag, even if a checkout is available.
data Member
  = Regular FilePath !SHA256 Bool
  | Directory FilePath
  | Unsupported FilePath
  deriving (Eq, Show)

data Problem = Problem FilePath Reason deriving (Eq, Ord, Show)

data Reason
  = EmptyInventory
  | UnsafeExpectedPath
  | UnsafeMemberPath
  | RepeatedExpected Int
  | RepeatedMember Int
  | FileIsParent
  | Missing
  | Unlisted
  | UnexpectedType
  | DigestMismatch SHA256 SHA256  -- ^ Expected, observed.
  | ExecutableMismatch Bool Bool  -- ^ Expected, observed.
  deriving (Eq, Ord, Show)

-- | Compare an independently recorded digest with the exact bytes about
-- to be read. Use the same buffer for decoding after a successful check.
checkDigest :: FilePath -> SHA256 -> B.ByteString -> [Problem]
checkDigest name expected bytes =
  map (Problem name) (digestErrors expected (sha256 bytes))

digestErrors :: SHA256 -> SHA256 -> [Reason]
digestErrors expected actual = [DigestMismatch expected actual | expected /= actual]

-- | Relative slash-separated paths. Never clean up an unsafe spelling into
-- a match. Call before resolving inventory paths on disk.
validPath :: FilePath -> Bool
validPath path = all safe path && components path
  where
    safe c = c /= '\\' && c /= ':' && not (isControl c) && generalCategory c /= Surrogate
    components name = case break (== '/') name of
      (part, rest) -> part `notElem` ["", ".", ".."] && case rest of
        [] -> True
        _:more -> components more

-- A directory header can spell the same directory with one trailing slash.
-- Preserve any further slash so that validation rejects it.
memberPath :: Member -> FilePath
memberPath (Regular name _ _) = name
memberPath (Unsupported name) = name
memberPath (Directory name) = case reverse name of
  '/':rest -> reverse rest
  _ -> name

-- | An empty report means success. Directory headers are optional, but
-- only ancestors of expected files are permitted. Ambiguous groups have
-- no winner, even if both copies have identical bytes.
compareInventory :: [Expected] -> [Member] -> [Problem]
compareInventory expected members =
  [Problem "" EmptyInventory | null expected] ++
  concatMap check (Set.toAscList (Map.keysSet wanted <> Map.keysSet found))
  where
    wanted = Map.fromListWith (++) [(p, [e]) | e@(Expected p _ _) <- expected]
    found = Map.fromListWith (++) [(memberPath m, [m]) | m <- members]
    parents = Set.fromList
      [dir | p <- Map.keys wanted, validPath p,
             dir <- takeWhile (/= ".") (iterate takeDirectory (takeDirectory p))]
    check p = map (Problem p) $
      [UnsafeExpectedPath | not (null es), not (validPath p)] ++
      [UnsafeMemberPath | not (null ms), not (validPath p)] ++
      [RepeatedExpected (length es) | length es > 1] ++
      [RepeatedMember (length ms) | length ms > 1] ++
      [FileIsParent | not (null es), Set.member p parents] ++
      case (es, ms) of
        (_, _:_:_) -> []
        (_, []) -> [Missing]
        (_, [Unsupported _]) -> [UnexpectedType]
        ([], [Directory _]) | Set.member p parents -> []
        ([], _) -> [Unlisted]
        (_, [Directory _]) -> [UnexpectedType]
        ([Expected _ digest mode], [Regular _ actual executable]) ->
          digestErrors digest actual ++
          [ExecutableMismatch required executable | Just required <- [mode], required /= executable]
        _ -> []
      where
        es = Map.findWithDefault [] p wanted
        ms = Map.findWithDefault [] p found

-- | Sorted ASCII bytes with quoted, escaped paths. Write with ByteString IO
-- so the process locale cannot alter the report.
renderReport :: [Problem] -> B.ByteString
renderReport problems = C.pack (unlines [show p ++ " " ++ show reason | Problem p reason <- sort problems])
