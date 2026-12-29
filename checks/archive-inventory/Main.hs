-- External fixture callers. None of the reader, package or ledger policy
-- below is part of the archive-inventory library.
module Main (main) where

import qualified Codec.Archive.Tar as Tar
import qualified Codec.Archive.Tar.Entry as Entry
import qualified Codec.Compression.GZip as GZip
import Control.Monad (forM, forM_, unless)
import Data.Bits ((.&.))
import qualified Data.ByteString as B
import qualified Data.ByteString.Lazy as L
import Data.List (stripPrefix)
import System.FilePath.Posix ((</>))
import System.IO (IOMode(ReadMode), withBinaryFile)
import System.Posix.Files (fileMode, getSymbolicLinkStatus, isRegularFile)
import Verification.Archive.Inventory

main :: IO ()
main = do
  ollama
  hekate
  let names = ["Łódź/α", ".hidden", "a\nb"]
      errors = compareInventory [] (map Unsupported names)
  expect "escaped paths" [Problem "" EmptyInventory, Problem ".hidden" UnexpectedType,
                          Problem "a\nb" UnsafeMemberPath, Problem "a\nb" UnexpectedType,
                          Problem "Łódź/α" UnexpectedType] errors
  B.putStr (renderReport errors)

-- Compare both builders with a separate Cabal source listing and the
-- original source bytes. Directory headers may differ between builders.
ollama :: IO ()
ollama = do
  let top = "ollama-api-0.1.3.0"
  paths <- lines <$> readFile "ollama.list"
  expected <- source "ollama-api" top [maybe p id (stripPrefix "./" p) | p <- paths]
  require "Ollama list" (length expected == 85)
  forM_ ["stack", "cabal"] $ \builder -> do
    entries <- archive (builder </> top ++ ".tar.gz")
    exercise (builder ++ " " ++ top) expected entries (top </> "README.md")

-- Hekate selects explicit manifests and records compressed archive digests.
-- The Git executable bit is independent of the mode actually being shipped.
hekate :: IO ()
hekate = do
  let packages = ["hekate-shared", "hekate-client", "hekate-server", "triage"]
  forM_ packages $ \name -> do
    let triage = name == "triage"
        top = name ++ if triage then "-0.2.0.14" else "-0.1.0.0"
        root = "hekate" </> (if triage then "examples" else "packages") </> name
    paths <- lines <$> readFile ("hekate/packaging/inventory" </> name ++ ".txt")
    expected <- source root top paths
    entries <- archive ("cabal" </> top ++ ".tar.gz")
    exercise top expected entries (top </> if triage then "peer.py" else "LICENSE")
    if triage then checkModes root top expected entries else pure ()

source :: FilePath -> FilePath -> [FilePath] -> IO [Expected]
source root top paths = forM paths $ \path -> do
  require "source path" (validPath path)
  let file = root </> path
  status <- getSymbolicLinkStatus file
  require file (isRegularFile status)
  bytes <- B.readFile file
  pure (Expected (top </> path) (sha256 bytes) Nothing)

-- Only these small, pinned fixtures. Bound the compressed and expanded
-- buffers, never stage members, and keep the raw entry list intact.
archive :: FilePath -> IO [Tar.Entry]
archive file = do
  let limit = 1024 * 1024
  raw <- withBinaryFile file ReadMode (\h -> B.hGet h (limit + 1))
  require "compressed limit" (B.length raw <= limit)
  ledger <- lines <$> readFile "archives.sha256"
  digest <- maybe (fail ("missing, malformed or repeated digest for " ++ file)) pure
    (recorded file ledger)
  require "repeated digest" (recorded file (ledger ++ ledger) == Nothing)
  require "missing digest" (recorded file [] == Nothing)
  let binary = show digest ++ " *" ++ file
  require "binary marker" (recorded file [binary] == Just digest)
  require "mixed markers" (recorded file (binary : ledger) == Nothing)
  require "short duplicate" (recorded file (("abc  " ++ file) : ledger) == Nothing)
  expect "archive digest" [] (checkDigest file digest raw)
  let changed = B.snoc raw 0
  expect "changed archive" [Problem file (DigestMismatch digest (sha256 changed))]
    (checkDigest file digest changed)
  let expanded = L.take (4 * 1024 * 1024 + 1) (GZip.decompress (L.fromStrict raw))
  require "expanded limit" (L.length expanded <= 4 * 1024 * 1024)
  decode expanded

recorded :: FilePath -> [String] -> Maybe SHA256
recorded file ledger = do
  -- Parse before selecting the filename. A malformed second record must
  -- never disappear merely because its digest has the wrong width.
  rows <- traverse parseRow ledger
  case [digest | (name, digest) <- rows, name == file] of
    [digest] -> Just digest
    _ -> Nothing
  where
    parseRow row = case splitAt 64 row of
      (hex, ' ':marker:name) | marker `elem` " *" && validPath name -> do
        digest <- parseSHA256 hex
        pure (name, digest)
      _ -> Nothing

decode :: L.ByteString -> IO [Tar.Entry]
decode = collect (256 :: Int) . Tar.read
  where
    collect _ Tar.Done = pure []
    collect _ (Tar.Fail err) = fail (show err)
    collect 0 (Tar.Next _ _) = fail "fixture entry limit"
    collect remaining (Tar.Next entry rest) =
      (entry :) <$> collect (remaining - 1) rest

pathOf :: Tar.Entry -> FilePath
pathOf = Entry.fromTarPathToPosixPath . Entry.entryTarPath

observe :: Tar.Entry -> Member
observe entry = case Tar.entryContent entry of
  Tar.Directory -> Directory path
  Tar.NormalFile body _ -> Regular path (sha256 (L.toStrict body))
    (Entry.entryPermissions entry .&. 0o111 /= 0)
  _ -> Unsupported path
  where path = pathOf entry

-- Change real tar headers and payloads, then re-read the resulting archive.
replay :: [Expected] -> [Tar.Entry] -> IO [Problem]
replay expected entries = do
  decoded <- decode (Tar.write entries)
  pure (compareInventory expected (map observe decoded))

exercise :: String -> [Expected] -> [Tar.Entry] -> FilePath -> IO ()
exercise label expected entries target = do
  expect label [] (compareInventory expected (map observe entries))
  let rest = filter ((/= target) . pathOf) entries
      reject category replacement reason = do
        problems <- replay expected (replacement ++ rest)
        expect category [Problem target reason] problems
  entry <- case filter ((== target) . pathOf) entries of
    [e] -> pure e
    _ -> fail ("missing fixture file " ++ target)
  old <- case observe entry of
    Regular _ digest _ -> pure digest
    _ -> fail "expected a file"
  let changed = entry { Tar.entryContent = Tar.NormalFile (L.singleton 0) 1 }
  reject "missing" [] Missing
  reject "changed" [changed] (DigestMismatch old (sha256 (B.singleton 0)))
  reject "repeated" [entry, changed] (RepeatedMember 2)
  reject "special" [entry { Tar.entryContent = Tar.NamedPipe }] UnexpectedType
  link <- maybe (fail "link fixture") pure (Entry.toLinkTarget "elsewhere")
  reject "symlink" [entry { Tar.entryContent = Tar.SymbolicLink link }] UnexpectedType
  reject "hard link" [entry { Tar.entryContent = Tar.HardLink link }] UnexpectedType
  let extra = "unlisted.txt"
      escape = "../escape"
  paths <- mapM (either fail pure . Entry.toTarPath False) [extra, escape]
  problems <- replay expected (entries ++ map (\p -> Entry.fileEntry p L.empty) paths)
  expect "unlisted and unsafe"
    [Problem escape UnsafeMemberPath, Problem escape Unlisted, Problem extra Unlisted] problems
  putStrLn ("PASS " ++ label ++ " " ++ show (length expected) ++ " files, digest and controls")
  B.putStr (renderReport problems)

checkModes :: FilePath -> FilePath -> [Expected] -> [Tar.Entry] -> IO ()
checkModes root top expected entries = do
  let run = top </> "run.sh"
      peer = top </> "peer.py"
      strict path mode = [Expected p d (if p == path then Just mode else m) | Expected p d m <- expected]
  status <- getSymbolicLinkStatus (root </> "run.sh")
  peerStatus <- getSymbolicLinkStatus (root </> "peer.py")
  require "non-executable checkout peer" (fileMode peerStatus .&. 0o111 == 0)
  let checkout = fileMode status .&. 0o111 /= 0
  require "executable checkout" checkout
  expect "Cabal run.sh mode" [Problem run (ExecutableMismatch True False)]
    (compareInventory (strict run checkout) (map observe entries))
  -- A group/other executable bit also counts under this caller's policy.
  let change e | pathOf e == peer = e { Entry.entryPermissions = 0o2011 }
               | otherwise = e
  replay (strict peer False) (map change entries) >>=
    expect "changed peer mode" [Problem peer (ExecutableMismatch False True)]
  replay (strict peer True) (map change entries) >>= expect "archive-derived mode" []
  putStrLn "PASS Triage checkout and archive modes differ in both directions"

require :: String -> Bool -> IO ()
require label condition = unless condition (fail label)

expect :: String -> [Problem] -> [Problem] -> IO ()
expect label wanted actual = unless (wanted == actual) $
  fail (label ++ ": expected " ++ show wanted ++ ", got " ++ show actual)
