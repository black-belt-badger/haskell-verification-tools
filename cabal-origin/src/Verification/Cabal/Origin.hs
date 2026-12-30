-- | Filesystem checks for a trusted, quiescent build directory and store.
-- IO failures (including interrupted reads) propagate to the caller.
module Verification.Cabal.Origin
  ( Expected(..), verifyOrigin, verifyFile, verifyBinary
  , Receipt(..), verifyReceipt
  ) where

import Control.Monad (unless)
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as C
import Data.List (isPrefixOf, isSuffixOf, stripPrefix)
import qualified Data.Map.Strict as M
import qualified Data.Set as S
import System.Directory (canonicalizePath, executable, getPermissions)
import System.FilePath ((</>), addTrailingPathSeparator, takeFileName)
import System.Posix.Files (getFileStatus, isDirectory, isRegularFile)
import Verification.Cabal.Plan

-- | Supply independent expectations. Git pins identify a repository and
-- immutable revision. Secure Hackage pins additionally bind both digests.
data Expected
  = FromCheckout FilePath
  | FromArchive FilePath SHA256
  | FromGit String String
  | FromHackage String SHA256 SHA256
  deriving (Eq, Show)

require :: String -> Bool -> IO ()
require msg ok = unless ok (fail msg)

regular :: FilePath -> IO FilePath
regular path = do
  status <- getFileStatus path
  require ("not a regular file: " ++ path) (isRegularFile status)
  canonicalizePath path

-- | Check raw bytes, e.g. a cached archive, descriptor or installed data.
verifyFile :: FilePath -> SHA256 -> IO FilePath
verifyFile path wanted = do
  actual <- regular path
  bytes <- B.readFile actual
  require ("file digest mismatch: " ++ actual) (sha256 bytes == wanted)
  pure actual

-- | Return the verified observation with canonical local paths. For Git
-- and Hackage this checks what the solver selected, not the remote server.
verifyOrigin :: Unit -> String -> Expected -> IO Origin
verifyOrigin u version wanted = do
  let check field = require (unitId u ++ ": " ++ field ++ " mismatch")
      samePath a b = do
        actual <- canonicalizePath a
        expected <- canonicalizePath b
        check "canonical path" (actual == expected)
        pure actual
  check "version" (packageVersion u == version)
  case (origin u, wanted) of
    (Checkout p, FromCheckout q) -> do
      let directory path = do
            status <- getFileStatus path
            require (unitId u ++ ": not a checkout directory: " ++ path) (isDirectory status)
      mapM_ directory [p,q]
      Checkout <$> samePath p q
    (LocalTar p digest, FromArchive q expected) -> do
      check "source digest" (digest == expected)
      path <- regular p
      target <- regular q
      check "canonical path" (path == target)
      LocalTar <$> verifyFile path expected <*> pure digest
    (Git url tag _, FromGit location rev) -> do
      check "Git location" (url == location)
      check "Git revision" (tag == rev)
      pure (origin u)
    (Hackage url digest cabal, FromHackage uri expected descriptor) -> do
      check "Hackage URI" (url == uri)
      check "source digest" (digest == expected)
      check "descriptor digest" (cabal == descriptor)
      pure (origin u)
    _ -> fail (unitId u ++ ": unexpected source type")

-- | Require the planned executable to exist under a caller-selected root.
verifyBinary :: FilePath -> Component -> IO FilePath
verifyBinary root c = do
  path <- maybe (fail ("missing bin-file: " ++ componentName c)) regular (binFile c)
  parent <- canonicalizePath root
  require ("binary outside expected root: " ++ path)
    (addTrailingPathSeparator parent `isPrefixOf` path)
  getPermissions path >>= require ("not executable: " ++ path) . executable
  pure path

data Receipt = Receipt
  { receiptPath :: FilePath, receiptSource :: SHA256
  , receiptDependencies :: S.Set UnitId
  } deriving (Eq, Show)

-- | Pass the compiler-specific store directory, not a global store glob.
-- Cabal 3.16 on Linux appends SHA-256 of the entire receipt to the unit ID.
verifyReceipt :: FilePath -> Plan -> UnitId -> IO Receipt
verifyReceipt store plan ident = do
  u <- maybe (fail ("unknown unit " ++ ident)) pure (M.lookup ident (units plan))
  require ("not a global store unit: " ++ ident) (storeUnit u)
  digest <- case origin u of
    LocalTar _ d -> pure d
    Git _ _ d -> pure d
    Hackage _ d _ -> pure d
    _ -> fail ("expected a store source for " ++ ident)
  c <- case components u of
    [single] -> pure single
    _ -> fail ("unsupported multi-component receipt: " ++ ident)
  parent <- canonicalizePath store
  let path = parent </> ident </> "cabal-hash.txt"
      check field = require (ident ++ ": receipt " ++ field ++ " mismatch")
  file <- regular path
  check "path" (file == path)
  raw <- B.readFile file
  let fields = map (break (== ':')) (lines (C.unpack raw))
      field key = case [rest | (k,rest) <- fields, k == key] of
        [rest] | Just v <- stripPrefix ": " rest -> pure v
        _ -> fail (ident ++ ": missing or repeated receipt field " ++ key)
  pkg <- field "pkgid"
  check "package" (pkg == packageName u ++ "-" ++ packageVersion u)
  kind <- field "component"
  check "component" (Just kind == receiptComponent (componentName c))
  compiler <- field "compilerid"
  abi <- field "compilerabi"
  check "compiler" (compiler == compilerId plan && abi == compilerAbi plan
                    && takeFileName parent == compiler ++ "-" ++ abi)
  target <- field "platform"
  check "platform" (target == platform plan)
  source <- field "src"
  check "source" (parseSHA256 source == Just digest)
  recorded <- field "deps"
  let ids = splitIds recorded
      actual = S.fromList ids
  check "dependencies" (length ids == S.size actual && actual == depends c <> exeDepends c)
  check "hash" (("-" ++ show (sha256 raw)) `isSuffixOf` ident)
  pure (Receipt file digest actual)
  where
    splitIds "" = []
    splitIds xs = case break (== ',') xs of
      (x, ',':' ':rest) | not (null rest) -> x : splitIds rest
      _ -> [xs]

receiptComponent :: String -> Maybe String
receiptComponent "lib" = Just "ComponentLib"
receiptComponent name = case break (== ':') name of
  ("lib", ':':suffix) -> Just (named "ComponentSubLib" suffix)
  ("exe", ':':suffix) -> Just (named "ComponentExe" suffix)
  _ -> Nothing
  where named kind suffix = kind ++ " (UnqualComponentName " ++ show suffix ++ ")"
