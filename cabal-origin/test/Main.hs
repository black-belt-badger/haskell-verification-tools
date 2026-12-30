module Main (main) where

import Control.Concurrent (forkFinally, killThread, newEmptyMVar, putMVar, takeMVar)
import Control.Exception (AsyncException(ThreadKilled), IOException, bracket, fromException, try)
import Control.Monad (forM_, unless, void)
import qualified Data.ByteString.Char8 as B
import Data.List (intercalate, isInfixOf, stripPrefix)
import qualified Data.Set as S
import System.Directory (canonicalizePath, copyFile, createDirectory, createDirectoryLink,
                         createFileLink, withCurrentDirectory)
import System.FilePath ((</>))
import System.IO (IOMode(ReadWriteMode), hFlush, withBinaryFile)
import System.IO.Error (ioeGetErrorType, ioeGetFileName, tryIOError)
import System.IO.Temp (withSystemTempDirectory)
import System.Posix.Files (createNamedPipe, getFileStatus)
import System.Timeout (timeout)
import Verification.Cabal.Origin
import Verification.Cabal.Plan

assert :: String -> Bool -> IO ()
assert label ok = unless ok (fail label)

reject :: Show a => String -> Either String a -> IO ()
reject reason result = case result of
  Left message | reason `isInfixOf` message -> pure ()
  _ -> fail ("expected " ++ reason ++ ", got " ++ show result)

rejectIO :: String -> IO a -> IO ()
rejectIO reason action = do
  result <- try (void action) :: IO (Either IOException ())
  reject reason (either (Left . show) Right result)

swap :: String -> String -> String -> String
swap old new = go
  where
    go rest | Just suffix <- stripPrefix old rest = new ++ suffix
    go (c:cs) = c : go cs
    go [] = error ("missing fixture token " ++ old)

document :: [String] -> String
document rows = "{\"cabal-version\":\"3.16.1.0\",\"compiler-id\":\"ghc-9.10.3\"," ++
  "\"compiler-abi\":\"abcd\",\"arch\":\"x86_64\",\"os\":\"linux\",\"install-plan\":[" ++
  intercalate "," rows ++ "]}"

baseUnit, tool, app, fixture :: String
baseUnit = "{\"type\":\"pre-existing\",\"id\":\"base\",\"pkg-name\":\"base\",\"pkg-version\":\"4.20\",\"depends\":[]}"
tool = "{\"type\":\"configured\",\"style\":\"local\",\"id\":\"tool\",\"pkg-name\":\"generator\",\"pkg-version\":\"1\"," ++
  "\"pkg-src\":{\"type\":\"local\",\"path\":\"/tools\"},\"components\":{" ++
  "\"exe:gen\":{\"depends\":[\"base\"],\"exe-depends\":[]},\"lib\":{\"depends\":[],\"exe-depends\":[]}}}"
app = "{\"type\":\"configured\",\"style\":\"local\",\"id\":\"app\",\"pkg-name\":\"demo\",\"pkg-version\":\"1\"," ++
  "\"pkg-src\":{\"type\":\"local\",\"path\":\"/project\"},\"component-name\":\"exe:demo\"," ++
  "\"depends\":[],\"exe-depends\":[\"tool\"]}"
fixture = document [app,baseUnit,tool]

decode :: String -> Either String Plan
decode = decodePlan . B.pack

valid :: String -> IO Plan
valid = either fail pure . decode

main :: IO ()
main = do
  p <- valid fixture
  assert "version" (cabalVersion p == "3.16.1.0" && compilerId p == "ghc-9.10.3")
  assert "target" (compilerAbi p == "abcd" && platform p == "x86_64-linux")
  (_,c) <- either fail pure (select p "demo" "exe:demo")
  assert "build tool kept separate" (S.null (depends c) && exeDepends c == S.singleton "tool")
  assert "closure" (closure p "app" == Right (S.fromList ["tool","base"]))
  assert "reordered" (decode (document [tool,app,baseUnit]) == Right p)
  reject "unknown unit" (closure p "absent")
  reject "missing" (select p "demo" "lib")
  ambiguous <- valid (document [baseUnit,tool,app,swap "\"app\"" "\"other\"" app])
  reject "ambiguous" (select ambiguous "demo" "exe:demo")
  let bad reason input = reject reason (decode input)
  bad "empty install-plan" (document [])
  bad "duplicate unit ID" (document [baseUnit,baseUnit])
  bad "missing dependency" (document [app])
  bad "cyclic" (document [baseUnit,app,swap "[\"base\"]" "[\"tool\"]" tool])
  bad "expected library" (document [baseUnit,app,swap "[\"base\"]" "[\"app\"]" tool])
  bad "expected executable" (document [baseUnit,tool,swap "[\"tool\"]" "[\"base\"]" app])
  bad "conflicting origins" (document [baseUnit,tool,app,swap "/project" "/elsewhere" (swap "\"app\"" "\"other\"" app)])
  forM_ [("3.16.1.0","4.0","unsupported cabal-version"),
         ("configured","unknown","unsupported unit type"),
         ("\"type\":\"local\"","\"type\":\"remote-tar\"","unsupported source"),
         ("compiler-abi","omitted","compiler-abi"),
         ("\"os\"","\"omitted\"","os"),
         ("\"style\":\"local\"","\"style\":\"unknown\"","unsupported style"),
         ("\"exe:gen\":{","\"exe:gen\":{\"pkg-src\":{},","conflicting field"),
         ("/project","relative","absolute path"),
         ("\"exe:demo\"","\"bogus\"","unsupported component"),
         ("\"id\":\"app\"","\"id\":\"../escape\"","identifier"),
         ("\"/project\"","\"/project\",\"path\":\"/other\"","duplicate JSON key"),
         ("\"id\":\"app\"","\"id\":\"app\",\"\\u0069d\":\"app\"","duplicate JSON key"),
         ("\"components\":{","\"depends\":[],\"components\":{","conflicting field"),
         ("\"depends\":[],","\"bin-file\":null,\"depends\":[],","String"),
         ("[\"tool\"]","[\"tool\",\"tool\"]","duplicate dependency"),
         ("\"exe-depends\":[\"tool\"]","\"other\":[]","exe-depends")] $
    \(old,new,reason) -> bad reason (swap old new fixture)
  forM_ [0 .. length fixture - 1] $ \n -> bad "" (take n fixture)
  bad "" (fixture ++ "{}")
  bad "" (fixture ++ "garbage")
  sourceTests
  withSystemTempDirectory "checkout" checkoutTests
  withSystemTempDirectory "plan" diskTests
  putStrLn ("PASS graph, source kinds, conflicts, disk substitutions and all " ++
            show (length fixture) ++ " incomplete prefixes")

sourceTests :: IO ()
sourceTests = do
  let hash = show (sha256 B.empty)
      replaceSource s = swap "{\"type\":\"local\",\"path\":\"/project\"}" s app
      repo = replaceSource ("{\"type\":\"repo-tar\",\"repo\":{\"type\":\"secure-repo\"," ++
        "\"uri\":\"https://hackage.haskell.org/\"}},\"pkg-src-sha256\":\"" ++ hash ++
        "\",\"pkg-cabal-sha256\":\"" ++ hash ++ "\"")
      tag = replicate 40 'a'
      git = replaceSource ("{\"type\":\"source-repo\",\"source-repo\":{\"type\":\"git\"," ++
        "\"location\":\"file:///repo\",\"tag\":\"" ++ tag ++ "\"}},\"pkg-src-sha256\":\"" ++ hash ++ "\"")
      plan row = document [baseUnit,tool,row]
      bad reason row = reject reason (decode (plan row))
      conflict row = reject "conflicting origins" (decode (document [baseUnit,tool,repo,swap "\"app\"" "\"other\"" row]))
  let withStyle style = do
        p <- valid (plan (swap "\"style\":\"local\"" ("\"style\":" ++ show style) repo))
        fst <$> either fail pure (select p "demo" "exe:demo")
  local <- withStyle "local"
  inplace <- withStyle "inplace"
  global <- withStyle "global"
  original <- valid (plan repo)
  (base,_) <- either fail pure (select original "base" "lib")
  let samples = [local,inplace,global,base]
  assert "Hackage origin independent of style" (origin local == origin inplace && origin inplace == origin global)
  assert "configured and pre-existing styles"
    (map buildStyle samples == [Just Local, Just Inplace, Just Global, Nothing])
  assert "only global units use store receipts" (map storeUnit samples == [False,False,True,False])
  bad "secure Hackage" (swap "secure-repo" "remote-repo" repo)
  bad "secure Hackage" (swap "hackage.haskell.org" "other.invalid" repo)
  bad "pkg-cabal-sha256" (swap "pkg-cabal-sha256" "omitted" repo)
  bad "pkg-src-sha256" (swap hash "abc" repo)
  bad "pinned Git" (swap tag "main" git)
  bad "conflicting field" (swap "\"tag\":" "\"branch\":\"main\",\"tag\":" git)
  conflict (swap ("cabal-sha256\":\"" ++ hash) ("cabal-sha256\":\"" ++ replicate 64 '0') repo)
  conflict git
  p <- valid (plan git)
  (u,_) <- either fail pure (select p "demo" "exe:demo")
  rejectIO "Git location" (verifyOrigin u "1" (FromGit "file:///other" tag))
  rejectIO "version" (verifyOrigin u "2" (FromGit "file:///repo" tag))

checkoutTests :: FilePath -> IO ()
checkoutTests dir = do
  root <- canonicalizePath dir
  let expected = root </> "demo"
      cwd = root </> "other"
      path = cwd </> "plan.json"
      input name = B.pack (swap "/project" name fixture)
      verify name wanted = do
        B.writeFile path (input name)
        p <- readPlanAt root path
        (u,_) <- either fail pure (select p "demo" "exe:demo")
        verifyOrigin u "1" (FromCheckout wanted)
      check name = verify name expected
  mapM_ createDirectory [expected, cwd, cwd </> "demo"]
  createDirectoryLink expected (root </> "alias")
  withCurrentDirectory cwd $ do
    forM_ ["./demo", expected, "alias"] $ \name -> do
      observed <- check name
      assert "canonical project checkout" (observed == Checkout expected)
    -- #27: compare against the OS directly, without assuming English
    -- strerror text. Exercise each side with a known good counterpart.
    bounded <- timeout 5000000 $ do
      forM_ [replicate 300 'p', "missing"] $ \name -> do
        let bad = root </> name
        Left cause <- tryIOError (getFileStatus bad)
        forM_ [verify bad bad, check ("./" ++ name), verify expected bad] $ \action -> do
          result <- tryIOError action
          case result of
            Left err | ioeGetFileName err == Just bad, ioeGetErrorType err == ioeGetErrorType cause,
                       show cause `isInfixOf` show err -> pure ()
            _ -> fail ("expected " ++ show cause ++ ", got " ++ show result)
      rejectIO ("not a checkout directory: " ++ path) (check path)
      rejectIO ("not a checkout directory: " ++ path) (verify expected path)
    assert "checkout lookup tests timed out" (bounded == Just ())
    putStrLn "PASS observed and expected checkout lookup errors, paths and non-directories"
    rejectIO "canonical path" (check "other/demo")
    rejectIO "absolute path" (readPlan path)
    reject "absolute path" (decodePlanAt "." (input "demo"))
    reject "absolute path" (decodePlanAt root (input ""))
    reject "absolute path" (decodePlanAt root (input "demo\\n"))
    reject "absolute path" (decodePlanAt root (B.pack (swap "\"depends\":[]"
      "\"bin-file\":\"bin/app\",\"depends\":[]" fixture)))
  putStrLn "PASS project-relative and absolute checkouts, symlink, cwd decoy and rejection controls"

diskTests :: FilePath -> IO ()
diskTests dir = do
  let file = dir </> "archive"
      other = file ++ ".copy"
      alias = file ++ ".link"
      bytes = B.pack "candidate"
      digest = sha256 bytes
      row = swap "\"local\",\"path\":\"/project\"}" ("\"local-tar\",\"path\":" ++ show file ++
        "},\"pkg-src-sha256\":\"" ++ show digest ++ "\"") app
      path = dir </> "plan.json"
  rejectIO path (readPlan path)
  reject "absolute path" (decodePlanAt dir (B.pack (document [baseUnit,tool,swap file "archive" row])))
  B.writeFile path (B.pack (document [baseUnit,tool,row]))
  p <- readPlan path
  (u,c) <- either fail pure (select p "demo" "exe:demo")
  let check f = verifyOrigin u "1" (FromArchive f digest)
  rejectIO file (check file)
  rejectIO "missing bin-file" (verifyBinary dir c)
  B.writeFile file bytes
  copyFile file other
  createFileLink file alias
  void (check alias)
  rejectIO "canonical path" (check other)
  B.writeFile file (B.pack "changed")
  rejectIO "file digest" (check file)
  B.writeFile path (B.pack "{")
  rejectIO path (readPlan path)
  interrupted (dir </> "unfinished")

-- A complete JSON value is still provisional until EOF. Write more than
-- pipe capacity so the reader has made progress before cancellation.
interrupted :: FilePath -> IO ()
interrupted pipe = do
  createNamedPipe pipe 0o600
  result <- timeout 10000000 $ withBinaryFile pipe ReadWriteMode $ \writer -> do
    done <- newEmptyMVar
    bracket (forkFinally (readPlan pipe) (putMVar done)) killThread $ \reader -> do
      B.hPut writer (B.pack fixture <> B.replicate (2 * 1024 * 1024) ' ')
      hFlush writer
      killThread reader
      takeMVar done
  case result of
    Just (Left err) | fromException err == Just ThreadKilled -> pure ()
    _ -> fail ("expected interrupted read, got " ++ show result)
