{-# LANGUAGE OverloadedStrings #-}
-- | Read strict Cabal 3.16 plan evidence. No solver or package database IO.
module Verification.Cabal.Plan
  ( Plan, cabalVersion, compilerId, units, readPlan, decodePlan
  , Unit, UnitId, unitId, packageName, packageVersion, origin, components
  , Component, componentName, depends, exeDepends, binFile
  , Origin(..), SHA256, parseSHA256, sha256, select, closure
  ) where

import Control.Monad (unless, when)
import Data.Aeson (Object, (.:), (.:!), withObject)
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.KeyMap as KM
import Data.Aeson.Types (Parser, parseEither)
import qualified Data.ByteString as B
import Data.Char (isAscii, isAlphaNum, isControl, isDigit, isHexDigit)
import Data.Graph (SCC(..), stronglyConnComp)
import Data.List (isPrefixOf)
import qualified Data.Map.Strict as M
import qualified Data.Set as S
import System.FilePath (isAbsolute)
import Verification.Archive.Inventory (SHA256, parseSHA256, sha256)
import Verification.Cabal.JSON (uniqueJSON)

type UnitId = String

data Plan = Plan
  { cabalVersion :: String, compilerId :: String, units :: M.Map UnitId Unit }
  deriving (Eq, Ord, Show)

data Unit = Unit
  { unitId :: UnitId, packageName :: String, packageVersion :: String
  , origin :: Origin, components :: [Component]
  } deriving (Eq, Ord, Show)

data Component = Component
  { componentName :: String, depends :: S.Set UnitId, exeDepends :: S.Set UnitId
  , binFile :: Maybe FilePath
  } deriving (Eq, Ord, Show)

-- | File paths here have the spelling recorded by Cabal. Verification
-- resolves local paths against the filesystem, never the caller's cwd.
data Origin
  = PreExisting
  | Checkout FilePath
  | LocalTar FilePath SHA256
  | Git String String SHA256  -- ^ Location, full commit, source digest.
  | Hackage String SHA256 SHA256  -- ^ Secure URI, archive, selected descriptor.
  deriving (Eq, Ord, Show)

readPlan :: FilePath -> IO Plan
readPlan path = B.readFile path >>= either (fail . ((path ++ ": ") ++)) pure . decodePlan

decodePlan :: B.ByteString -> Either String Plan
decodePlan bytes = uniqueJSON bytes >>= parseEither (withObject "plan" parsePlan)

parsePlan :: Object -> Parser Plan
parsePlan o = do
  version <- o .: "cabal-version"
  unless ("3.16." `isPrefixOf` version && dotted version) (fail "unsupported cabal-version")
  compiler <- o .: "compiler-id" >>= identifier
  rows <- o .: "install-plan" >>= mapM (withObject "unit" parseUnit)
  let table = M.fromList [(unitId u, u) | u <- rows]
      sources = M.fromListWith S.union
        [((packageName u, packageVersion u), S.singleton (origin u)) |
         u <- rows, origin u /= PreExisting]
      edges = [(unitId u, unitId u, S.toList (children u)) | u <- rows]
  when (null rows) (fail "empty install-plan")
  unless (M.size table == length rows) (fail "duplicate unit ID")
  case M.keys (M.filter ((> 1) . S.size) sources) of
    key:_ -> fail ("conflicting origins or revisions for " ++ show key)
    [] -> pure ()
  case S.lookupMin (S.unions (map children rows) S.\\ M.keysSet table) of
    Just missing -> fail ("missing dependency " ++ missing)
    Nothing -> pure ()
  case [xs | CyclicSCC xs <- stronglyConnComp edges] of
    xs:_ -> fail ("cyclic dependencies " ++ show xs)
    [] -> pure (Plan version compiler table)

identifier :: String -> Parser String
identifier s
  | any isAlphaNum s && all (\c -> isAscii c && (isAlphaNum c || c `elem` ("-_.+" :: String))) s = pure s
  | otherwise = fail ("invalid identifier " ++ show s)

dotted :: String -> Bool
dotted s = case span isDigit s of
  ("", _) -> False
  (_, "") -> True
  (_, '.':rest) -> dotted rest
  _ -> False

forbid :: Object -> [Key.Key] -> Parser ()
forbid o keys = case filter (`KM.member` o) keys of
  key:_ -> fail ("conflicting field " ++ show key)
  [] -> pure ()

parseUnit :: Object -> Parser Unit
parseUnit o = do
  ident <- o .: "id" >>= identifier
  name <- o .: "pkg-name" >>= identifier
  version <- o .: "pkg-version"
  unless (dotted version) (fail "invalid pkg-version")
  kind <- o .: "type" :: Parser String
  (src, cs) <- case kind of
    "pre-existing" -> do
      forbid o ["pkg-src", "pkg-src-sha256", "pkg-cabal-sha256", "component-name",
                "components", "exe-depends", "bin-file"]
      ds <- dependencies o "depends"
      pure (PreExisting, [Component "lib" ds S.empty Nothing])
    "configured" -> do
      src <- o .: "pkg-src" >>= withObject "pkg-src" (parseSource o)
      cs <- if KM.member "components" o then do
          forbid o ["component-name", "depends", "exe-depends", "bin-file"]
          parts <- o .: "components" :: Parser Object
          when (KM.null parts) (fail "empty components")
          let nested key part = do
                forbid part ["component-name", "components"]
                parseComponent (Key.toString key) part
          mapM (\(key,v) -> withObject "component" (nested key) v) (KM.toList parts)
        else do
          target <- o .: "component-name"
          (:[]) <$> parseComponent target o
      pure (src, cs)
    _ -> fail ("unsupported unit type " ++ kind)
  pure (Unit ident name version src cs)

parseComponent :: String -> Object -> Parser Component
parseComponent name o = do
  case break (== ':') name of
    ("lib", "") -> pure ()
    ("setup", "") -> pure ()
    (kind, ':':suffix) | kind `elem` ["lib","exe","test","bench","flib"] ->
      identifier suffix >> pure ()
    _ -> fail ("unsupported component " ++ show name)
  ds <- dependencies o "depends"
  es <- dependencies o "exe-depends"
  binary <- o .:! "bin-file" >>= traverse absolute
  pure (Component name ds es binary)

dependencies :: Object -> Key.Key -> Parser (S.Set UnitId)
dependencies o key = do
  ds <- o .: key >>= mapM identifier
  let ids = S.fromList ds
  unless (S.size ids == length ds) (fail ("duplicate dependency in " ++ show key))
  pure ids

absolute :: FilePath -> Parser FilePath
absolute p
  | isAbsolute p && not (any isControl p) = pure p
  | otherwise = fail ("expected absolute path " ++ show p)

parseSource :: Object -> Object -> Parser Origin
parseSource row src = do
  kind <- src .: "type" :: Parser String
  let digest k = row .: k >>= maybe (fail ("invalid " ++ show k)) pure . parseSHA256
      archive = digest "pkg-src-sha256"
      path = src .: "path" >>= absolute
      fields obj keys = forbid obj (filter (`notElem` keys) (KM.keys obj))
  unless (kind == "repo-tar") (forbid row ["pkg-cabal-sha256"])
  case kind of
    "local" -> do
      fields src ["type","path"]
      forbid row ["pkg-src-sha256"]
      Checkout <$> path
    "local-tar" -> do
      fields src ["type","path"]
      LocalTar <$> path <*> archive
    "source-repo" -> do
      fields src ["type","source-repo"]
      git <- src .: "source-repo"
      fields git ["type","location","tag"]
      vcs <- git .: "type" :: Parser String
      url <- git .: "location"
      rev <- git .: "tag"
      unless (vcs == "git" && not (null url) && not (any isControl url)
              && length rev == 40 && all isHexDigit rev) (fail "expected pinned Git source")
      Git url rev <$> archive
    "repo-tar" -> do
      fields src ["type","repo"]
      repo <- src .: "repo"
      fields repo ["type","uri"]
      secure <- repo .: "type" :: Parser String
      uri <- repo .: "uri"
      unless (secure == "secure-repo" && uri `elem`
              ["https://hackage.haskell.org/", "http://hackage.haskell.org/"])
        (fail "expected secure Hackage origin")
      Hackage uri <$> archive <*> digest "pkg-cabal-sha256"
    _ -> fail ("unsupported source " ++ kind)

-- | Require exactly one match, including across package versions.
select :: Plan -> String -> String -> Either String (Unit, Component)
select plan name target =
  case [(u,c) | u <- M.elems (units plan), packageName u == name,
                c <- components u, componentName c == target] of
    [match] -> Right match
    [] -> Left ("missing " ++ name ++ " " ++ target)
    _ -> Left ("ambiguous " ++ name ++ " " ++ target)

children :: Unit -> S.Set UnitId
children = S.unions . map (\c -> depends c <> exeDepends c) . components

-- | Transitive unit dependencies including build tools, excluding the root.
-- Multi-component rows contribute the union of their component edges.
closure :: Plan -> UnitId -> Either String (S.Set UnitId)
closure plan root = S.delete root <$> go S.empty [root]
  where
    go seen [] = Right seen
    go seen (k:ks)
      | S.member k seen = go seen ks
      | otherwise = case M.lookup k (units plan) of
          Nothing -> Left ("unknown unit " ++ k)
          Just u -> go (S.insert k seen) (S.toList (children u) ++ ks)
