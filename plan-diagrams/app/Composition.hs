{-# LANGUAGE OverloadedStrings #-}

module Composition (compose, detailUrl, validRepository, segment, Member(..), Key(..),
                    Observation(..), PinnedView(..), validMember, readPinnedView, observe, observePinned,
                    readInput, decode, digest, ensure) where

import Control.Monad (unless)
import Data.Aeson (FromJSON(..), ToJSON(..), Value, encode, object, withObject, (.:), (.:?), (.=))
import qualified Data.Aeson.KeyMap as KM
import Data.Aeson.Types (parseEither)
import qualified Data.ByteString as B
import qualified Data.ByteString.Lazy as L
import Data.Char (isAscii, isAlphaNum, isHexDigit, toLower)
import Data.List (sortOn)
import qualified Data.Map.Strict as M
import qualified Data.Set as S
import Data.Version (showVersion)
import qualified Paths_plan_diagrams as Package
import System.Directory (canonicalizePath, createDirectory, doesPathExist, renameDirectory)
import System.Exit (die)
import System.FilePath ((</>), dropTrailingPathSeparator, splitDirectories, takeDirectory)
import System.IO (IOMode(ReadMode), withBinaryFile)
import System.IO.Temp (withTempDirectory)
import System.Posix.Files (getSymbolicLinkStatus, isDirectory, isRegularFile)
import Svg (renderSvg)
import Verification.Cabal.JSON (uniqueJSON)
import Verification.Cabal.Plan (sha256)

data Catalog = Catalog Int [Member]
data Member = Member
  { name :: String, repository :: String, sourceRevision :: String
  , publicationRevision :: String, bundle :: String, manifestSha256 :: String, view :: String
  }
data Manifest = Manifest Int (Maybe String) String String [ManifestView]
data ManifestView = ManifestView String String FilePath String (Maybe FilePath) (Maybe String)
data PinnedView = PinnedView FilePath B.ByteString String (Maybe FilePath) (Maybe String) Value
data Evidence = Evidence Int Context String [Node] [Edge]
data Context = Context String String String String deriving (Eq, Ord)
data Node = Node String String String String (Maybe String) (Maybe (M.Map String Bool)) Source
data Source = Checkout | Git String String | Installed | Archive String (Maybe String)
data Edge = Edge String String String
data SourceKey = Revision String | Unit String | Content String (Maybe String) deriving (Eq, Ord)
data Key = Key String String (Maybe String) Context (Maybe (M.Map String Bool)) SourceKey (Maybe String)
  deriving (Eq, Ord)
data Observation = Observation Member Value Key [(Key, Value)] [(Key, Key, String)]

instance FromJSON Catalog where
  parseJSON = withObject "composition catalog" $ \o -> do
    unless (KM.size o == 2) (fail "Expected schema and members")
    Catalog <$> o .: "schema" <*> o .: "members"

instance FromJSON Member where
  parseJSON = withObject "pinned member" $ \o -> do
    unless (KM.size o == 7) (fail "Expected seven member fields")
    Member <$> o .: "name" <*> o .: "repository" <*> (lower <$> o .: "sourceRevision") <*> (lower <$> o .: "publicationRevision")
      <*> o .: "bundle" <*> (lower <$> o .: "manifestSha256") <*> o .: "view"

instance FromJSON Manifest where
  parseJSON = withObject "published diagram index" $ \o ->
    Manifest <$> o .: "schema" <*> (fmap lower <$> o .: "sourceRevision") <*> o .: "generatorVersion"
      <*> (lower <$> o .: "recipeSha256") <*> o .: "views"

instance FromJSON ManifestView where
  parseJSON = withObject "published diagram view" $ \o ->
    ManifestView <$> o .: "name" <*> o .: "kind" <*> o .: "evidence" <*> (lower <$> o .: "evidenceSha256")
      <*> o .:? "render" <*> (fmap lower <$> o .:? "renderSha256")

instance FromJSON Evidence where
  parseJSON = withObject "Cabal dependency evidence" $ \o ->
    Evidence <$> o .: "schema" <*> (Context <$> o .: "configuration" <*> o .: "compiler"
      <*> o .: "compilerAbi" <*> o .: "platform") <*> o .: "root" <*> o .: "nodes" <*> o .: "directEdges"

instance FromJSON Node where
  parseJSON = withObject "dependency node" $ \o ->
    Node <$> o .: "id" <*> o .: "unit" <*> o .: "package" <*> o .: "version" <*> o .: "component"
      <*> o .: "flags" <*> o .: "source"

instance FromJSON Source where
  parseJSON = withObject "dependency source" $ \o -> do
    kind <- o .: "kind"
    case kind :: String of
      "checkout" -> pure Checkout
      "git" -> Git <$> (lower <$> o .: "revision") <*> (lower <$> o .: "sha256")
      "pre-existing" -> pure Installed
      "local-tar" -> Archive <$> (lower <$> o .: "sha256") <*> pure Nothing
      "hackage" -> Archive <$> (lower <$> o .: "sha256") <*> (Just . lower <$> o .: "descriptorSha256")
      _ -> fail "Unsupported dependency source"

instance FromJSON Edge where
  parseJSON = withObject "dependency edge" $ \o -> Edge <$> o .: "from" <*> o .: "to" <*> o .: "planField"

instance ToJSON Key where
  toJSON (Key package version component (Context configuration compiler abi platform) flags origin unresolved) =
    object ["package" .= package, "version" .= version, "component" .= component, "configuration" .= configuration,
            "compiler" .= compiler, "compilerAbi" .= abi, "platform" .= platform, "flags" .= flags,
            "source" .= source, "unresolvedUnit" .= unresolved]
    where
      source = case origin of
        Revision rev -> object ["revision" .= rev]
        Unit ident -> object ["unit" .= ident]
        Content archive descriptor -> object ["archiveSha256" .= archive, "descriptorSha256" .= descriptor]

identifier :: String -> Bool
identifier text = not (null text) && length text <= 160 &&
  all (\c -> isAscii c && (isAlphaNum c || elem c ("-_.+" :: String))) text

segment :: String -> Bool
segment text = identifier text && text /= "." && text /= ".."

hex :: Int -> String -> Bool
hex size text = length text == size && all isHexDigit text

lower :: String -> String
lower = map toLower

digest :: B.ByteString -> String
digest = show . sha256

ensure :: Bool -> String -> IO ()
ensure condition message = unless condition (die message)

readInput :: Int -> FilePath -> IO B.ByteString
readInput limit path = do
  status <- getSymbolicLinkStatus path
  ensure (isRegularFile status) ("Expected a regular composition input at " ++ path)
  withBinaryFile path ReadMode $ \handle -> do
    bytes <- B.hGet handle (limit + 1)
    ensure (B.length bytes <= limit) ("Composition input exceeds size limit at " ++ path)
    pure bytes

decode :: FromJSON a => B.ByteString -> IO a
decode = either die pure . (>>= parseEither parseJSON) . uniqueJSON

detail :: Member -> String
detail member = detailUrl (repository member) (publicationRevision member) (view member)

detailUrl :: String -> String -> String -> String
detailUrl repo revision target = "https://github.com/" ++ repo ++ "/blob/" ++ revision ++
  "/derived/repo/diagrams/" ++ target ++ "/dependencies.svg"

validRepository :: String -> Bool
validRepository namespace = case splitDirectories namespace of
  [owner, repo] -> all segment [owner,repo] && namespace == owner ++ "/" ++ repo
  _ -> False

validMember :: Member -> Bool
validMember member = all segment [name member,bundle member,view member] && validRepository (repository member) &&
  hex 40 (sourceRevision member) && hex 40 (publicationRevision member) && hex 64 (manifestSha256 member)

readPinnedView :: String -> FilePath -> Member -> IO PinnedView
readPinnedView expectedKind artifacts member = do
  let directory = artifacts </> bundle member
      label = name member
      expectedEvidence = view member </> "evidence.json"
      matches (ManifestView target _ _ _ _ _) = target == view member
  ensureDirectory directory
  bytes <- readInput (256 * 1024) (directory </> "index.json")
  ensure (digest bytes == manifestSha256 member) ("Manifest pin mismatch for " ++ label)
  Manifest schema revision generator recipe views <- decode bytes
  ensure (schema == 1 && maybe True (== sourceRevision member) revision && hex 64 recipe)
    ("Invalid publication or source revision for " ++ label)
  (hash,renderPath,renderPin) <- case filter matches views of
    [ManifestView _ kind path evidenceHash render renderHash]
      | kind == expectedKind && path == expectedEvidence && hex 64 evidenceHash -> pure (evidenceHash,render,renderHash)
    _ -> die ("Expected one pinned " ++ expectedKind ++ " view for " ++ label)
  ensureDirectory (directory </> view member)
  evidence <- readInput (2 * 1024 * 1024) (directory </> expectedEvidence)
  ensure (digest evidence == hash) ("Evidence digest mismatch for " ++ label)
  let detailLink = case (expectedKind,renderPath) of
        ("dependencies",_) -> detail member
        ("c4-dynamic",Just _) -> base ++ "c4-dynamic.svg"
        _ -> base ++ "evidence.json"
      base = "https://github.com/" ++ repository member ++ "/blob/" ++ publicationRevision member ++
        "/derived/repo/diagrams/" ++ view member ++ "/"
      provenance = object ["name" .= label, "repository" .= repository member, "view" .= view member,
        "sourceRevision" .= sourceRevision member, "publicationRevision" .= publicationRevision member,
        "manifestSha256" .= manifestSha256 member, "evidenceSha256" .= hash,
        "generatorVersion" .= generator, "recipeSha256" .= recipe, "detail" .= detailLink]
  pure (PinnedView (directory </> view member) evidence hash renderPath renderPin provenance)

observe :: FilePath -> Member -> IO Observation
observe artifacts member = do
  readPinnedView "dependencies" artifacts member >>= observePinned member

observePinned :: Member -> PinnedView -> IO Observation
observePinned member (PinnedView _ evidence _ _ _ provenance) = do
  let label = name member
  Evidence evidenceSchema context@(Context config compiler abi platform) root nodes edges <- decode evidence
  ensure (evidenceSchema == 1 && all identifier [config,compiler,abi,platform])
    ("Invalid build context for " ++ label)
  rows <- traverse (nodeRow member context) nodes
  let table = M.fromList [(ident, key) | (ident, key, _) <- rows]
      resolve ident = maybe (die ("Unresolved evidence node " ++ ident ++ " for " ++ label)) pure (M.lookup ident table)
  ensure (M.size table == length rows) ("Duplicate evidence node for " ++ label)
  rootKey <- resolve root
  relations <- traverse (\(Edge from to field) -> do
    ensure (elem field ["depends","exe-depends"]) ("Invalid edge field for " ++ label)
    (,,) <$> resolve from <*> resolve to <*> pure field) edges
  pure (Observation member provenance rootKey [(key, evidenceNode) | (_,key,evidenceNode) <- rows] relations)

ensureDirectory :: FilePath -> IO ()
ensureDirectory directory = do
  status <- getSymbolicLinkStatus directory
  ensure (isDirectory status) ("Expected a real composition directory at " ++ directory)

nodeRow :: Member -> Context -> Node -> IO (String, Key, Value)
nodeRow member context (Node ident unit package version component flags source) = do
  ensure (all identifier [ident,unit,package,version] && maybe True validComponent component)
    ("Invalid identifiers in " ++ name member)
  (origin, archive) <- case source of
    Checkout -> pure (Revision (sourceRevision member), Nothing)
    Git rev hash -> do
      ensure (hex 40 rev && hex 64 hash) ("Invalid Git source in " ++ name member)
      pure (Revision rev, Just hash)
    Installed -> pure (Unit unit, Nothing)
    Archive hash descriptor -> do
      ensure (hex 64 hash && maybe True (hex 64) descriptor) ("Invalid archive source in " ++ name member)
      pure (Content hash descriptor, Nothing)
  let unresolved = case component of
        Nothing -> Just unit
        Just _ -> Nothing
      observed = object ["rootView" .= name member, "node" .= ident, "unit" .= unit, "gitArchiveSha256" .= archive]
  pure (ident, Key package version component context flags origin unresolved, observed)
  where
    validComponent part = case break (== ':') part of
      ("lib", "") -> True
      ("setup", "") -> True
      (kind, ':':suffix) -> elem kind ["lib","exe","test","bench","flib"] && identifier suffix
      _ -> False

nodeId :: Key -> String
nodeId = digest . L.toStrict . encode

overview :: [Observation] -> (Value, String, String)
overview views = (index, diagram, targets)
  where
    nodes = M.fromListWith (++) [(key,[witness]) | Observation _ _ _ rows _ <- views, (key,witness) <- rows]
    relations = M.fromListWith S.union
      [(edge,S.singleton (name member)) | Observation member _ _ _ edges <- views, edge <- edges]
    roots = S.fromList [root | Observation _ _ root _ _ <- views]
    aliases = M.fromAscList (zip (M.keys nodes) ["n" ++ show n | n <- [1 :: Int ..]])
    alias key = aliases M.! key
    index = object ["schema" .= (1 :: Int), "kind" .= ("project-overview" :: String),
      "generatorVersion" .= showVersion Package.version,
      "roots" .= [object ["input" .= input, "node" .= nodeId root] | Observation _ input root _ _ <- views],
      "nodes" .= [object ["id" .= nodeId key, "alias" .= alias key, "identity" .= key, "observedIn" .= reverse locations]
                 | (key, locations) <- M.toAscList nodes],
      "directEdges" .= [object ["from" .= nodeId from, "to" .= nodeId to, "planField" .= field, "observedIn" .= locations]
                       | ((from,to,field), locations) <- M.toAscList relations]]
    diagram = unlines (["@startuml", "title pinned-project / overview"] ++ map nodeLine (M.keys nodes) ++
      [alias from ++ " --> " ++ alias to ++ " : " ++ field | (from,to,field) <- M.keys relations] ++ ["@enduml"])
    nodeLine key@(Key package version component (Context config _ _ _) _ _ _) =
      "component \"" ++ package ++ " " ++ version ++ "\\n" ++ maybe "unit only" id component ++
      " [" ++ config ++ " " ++ take 12 (nodeId key) ++ "]\" as " ++ alias key ++
      if S.member key roots then " <<selected>>" else ""
    targets = unlines (["# Project diagram", "", "[Dependency overview](dependencies.svg)", "", "## Pinned target views", ""] ++
      ["- [" ++ name member ++ "](" ++ detail member ++ ")" | Observation member _ _ _ _ <- views])

compose :: FilePath -> FilePath -> FilePath -> FilePath -> IO ()
compose catalog artifacts assets destination = do
  Catalog schema members <- readInput (256 * 1024) catalog >>= decode
  let names = map name members
  ensure (schema == 1 && not (null members) && length members <= 32 &&
          S.size (S.fromList names) == length names && all validMember members) "Invalid pinned composition catalog"
  views <- traverse (observe artifacts) (sortOn name members)
  let (index, diagram, targets) = overview views
      output = dropTrailingPathSeparator destination
  parent <- canonicalizePath (takeDirectory output)
  exists <- doesPathExist output
  ensure (not exists) "Project diagram output directory must be fresh"
  withTempDirectory parent ".diagram-composition" $ \work -> do
    let raw = work </> "source"
        rendered = work </> "rendered"
    createDirectory raw
    L.writeFile (raw </> "evidence.json") (encode index <> "\n")
    writeFile (raw </> "dependencies.puml") diagram
    renderSvg assets raw rendered
    writeFile (rendered </> "targets.md") targets
    renameDirectory rendered output
