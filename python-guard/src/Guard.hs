module Guard (run, baseline) where

import qualified Codec.Archive.Tar as Tar
import qualified Codec.Archive.Tar.Entry as Entry
import qualified Codec.Compression.GZip as GZip
import Control.Exception (evaluate)
import Control.Monad (forM, unless, when)
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as C
import qualified Data.ByteString.Lazy as L
import Data.Char (isAlphaNum, isHexDigit, toLower)
import Data.List (nub)
import qualified Data.Text as T
import qualified Data.Text.Encoding as T
import System.Exit (ExitCode(..), die)
import System.IO (hClose, hFlush, hPutStrLn, stderr)
import System.Process
import Text.Read (readMaybe)
import Inventory
import Scan (scan)

baseline :: FilePath
baseline = ".python-guard.jsonl"

usage :: IO a
usage = die "usage: python-guard (inventory ROOT | validate ROOT | check ROOT BASE_SHA) [--archive LABEL FILE]..."

run :: [String] -> IO ()
run args = case args of
  "inventory":root:rest -> collect root rest >>= L.putStr . render
  "validate":root:rest -> verify root Nothing rest
  "check":root:sha:rest | length sha `elem` [40,64] && all isHexDigit sha ->
    verify root (Just sha) rest
  _ -> usage

verify :: FilePath -> Maybe String -> [String] -> IO ()
verify root target args = do
  -- Git also accepts a tree ID in <object>:<path>. Require the full,
  -- canonical ID of a commit before reading the trusted policy.
  case target of
    Just sha -> do
      resolved <- git root ["rev-parse","--verify",sha ++ "^{commit}"]
      unless (C.unpack (C.strip resolved) == map toLower sha) (die "expected a full commit ID")
    Nothing -> pure ()
  actual <- collect root args
  let load ref = do
        let spec = ref ++ ":" ++ baseline
        bytes <- git root ["show",spec]
        either (die . ((spec ++ ": ") ++)) pure (parse bytes)
  proposed <- load ""
  original <- traverse load target
  let (result,errors) = compareWith original proposed actual
  L.putStr (render result)
  hPutStrLn stderr ("Python inventory: " ++ summary result)
  unless (null errors) $ do
    mapM_ (hPutStrLn stderr) (take 20 errors)
    die ("Python guard failed: " ++ show (length errors) ++ " differences")

collect :: FilePath -> [String] -> IO Inventory
collect root args = do
  let pairs [] = pure []
      pairs ("--archive":label:file:xs)
        | label /= "git", not (null label), all (\c -> isAlphaNum c || c `elem` "-_.") label =
            ((label,file):) <$> pairs xs
      pairs _ = usage
  files <- pairs args
  let labels = map fst files
  when (nub labels /= labels) (die "duplicate archive label")
  hits <- tracked root
  members <- mapM (uncurry archive) files
  pure (inventory labels (hits ++ concat members))

-- Use Git's object database, not a filesystem walk. No symlink is followed,
-- no export-ignore rule applies, and the proposed baseline is staged too.
tracked :: FilePath -> IO [(Key,Int)]
tracked root = do
  prefix <- git root ["rev-parse","--show-prefix"]
  unless (C.null (C.strip prefix)) (die "ROOT must be the repository root")
  listing <- git root ["ls-files","--stage","-z"]
  let batch = (proc "git" ["--no-replace-objects","-C",root,"cat-file","--batch"])
                {std_in=CreatePipe, std_out=CreatePipe}
  withCreateProcess batch $ \mi mo _ child -> do
    input <- maybe (die "missing Git input") pure mi
    output <- maybe (die "missing Git output") pure mo
    hits <- forM (C.split '\0' (dropNul listing)) $ \item -> do
      let (info,tabName) = C.break (=='\t') item
      name <- either (die . show) (pure . T.unpack) (T.decodeUtf8' (B.drop 1 tabName))
      case map C.unpack (C.words info) of
        [mode,oid,"0"]
          | name == baseline && mode == "100644" -> pure []
          | name == baseline -> die "the baseline must be a regular non-executable file"
          | mode == "160000" -> pure [] -- a submodule's files belong to its own guard
          | otherwise -> do
              C.hPutStrLn input (C.pack oid)
              hFlush input
              header <- words . C.unpack <$> C.hGetLine output
              case header of
                [got,"blob",size] | got == oid, Just n <- readMaybe size -> do
                  bytes <- B.hGet output n
                  end <- C.hGetLine output
                  unless (B.length bytes == n && B.null end) (die "short Git object")
                  let found = scan "git" name (if mode == "120000" then B.empty else bytes)
                  _ <- evaluate (length found)
                  pure found
                _ -> die ("cannot read Git blob " ++ oid)
        _ -> die ("unmerged or invalid Git entry " ++ show name)
    hClose input
    success child
    pure (concat hits)
  where
    dropNul s = if B.null s then s else B.init s

git :: FilePath -> [String] -> IO B.ByteString
git root args = withCreateProcess ((proc "git" ("--no-replace-objects":"-C":root:args)) {std_out=CreatePipe}) $
  \_ mo _ child -> do
    output <- maybe (die "missing Git output") pure mo
    bytes <- B.hGetContents output
    success child
    pure bytes

success :: ProcessHandle -> IO ()
success child = do
  status <- waitForProcess child
  unless (status == ExitSuccess) (die ("Git failed: " ++ show status))

-- Inspect bytes directly. Never unpack or execute a member. Retain the full
-- member path so a different package or an extra copy remains observable.
archive :: String -> FilePath -> IO [(Key,Int)]
archive label file = do
  input <- L.readFile file
  let raw = if L.take 2 input == L.pack [31,139] then GZip.decompress input else input
      entries = Tar.decodeLongNames (Tar.read raw)
      -- Consume each body before advancing. Deferring the scans inside
      -- Either retains every uncompressed member until the end of the tar.
      inspect e more acc = case Tar.entryContent e of
        Tar.Directory -> more acc
        Tar.NormalFile body _ ->
          let hits = scan label name (L.toStrict body)
          in length hits `seq` more (hits ++ acc)
        _ -> Left ("unsupported member " ++ show name)
        where name = Entry.entryTarPath e
      failed err _ = Left (show err)
  either (die . ((file ++ ": ") ++)) pure $
    Tar.foldEntries inspect Right failed entries []
