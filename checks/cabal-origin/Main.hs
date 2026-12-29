-- External adopter contracts. No policy for these packages in the library.
module Main (main) where

import Control.Exception (IOException, finally, try)
import Control.Monad (forM_, unless, void)
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as C
import Data.List (isInfixOf, isPrefixOf)
import qualified Data.Set as S
import System.Directory
import System.FilePath
import System.IO.Temp (withSystemTempDirectory)
import Verification.Cabal.Origin
import Verification.Cabal.Plan

require :: String -> Bool -> IO ()
require msg ok = unless ok (fail msg)

reject :: String -> IO a -> IO ()
reject reason action = do
  result <- try (void action) :: IO (Either IOException ())
  case result of
    Left err | reason `isInfixOf` show err -> pure ()
    _ -> fail ("expected " ++ reason ++ ", got " ++ show result)

target :: Plan -> String -> String -> IO (Unit, Component)
target plan pkg component = either fail pure (select plan pkg component)

edge :: Component -> Unit -> IO ()
edge c u = require ("missing edge to " ++ unitId u) (S.member (unitId u) (depends c))

pin :: String -> SHA256
pin = maybe (error "bad fixture pin") id . parseSHA256

release :: Unit -> String -> String -> String -> IO ()
release u version source descriptor = do
  uri <- case origin u of
    Hackage url _ _ -> pure url  -- Both secure Cabal repository spellings.
    _ -> fail "expected Hackage"
  let expected = FromHackage uri (pin source) (pin descriptor)
  void (verifyOrigin u version expected)
  reject "descriptor digest" (verifyOrigin u version (FromHackage uri (pin source) (sha256 B.empty)))
  reject "source digest" (verifyOrigin u version (FromHackage uri (sha256 B.empty) (pin descriptor)))
  reject "unexpected source type" (verifyOrigin u version (FromArchive "candidate" (pin source)))

ollama :: IO ()
ollama = do
  p <- readPlan "evidence/ollama.json"
  (cli, app) <- target p "ollama-demo" "exe:ollama-demo"
  (spec, tests) <- target p "ollama-demo" "test:spec"
  (flow, workflow) <- target p "ollama-demo" "lib:demo-workflows"
  (api, _) <- target p "ollama-api" "lib"
  (client, public) <- target p "ollama-client" "lib"
  mapM_ (edge app) [flow,client]
  mapM_ (edge tests) [flow,api,client]
  mapM_ (edge workflow) [api,client]
  edge public api
  require "spec CLI build tool" (S.member (unitId cli) (exeDepends tests))
  forM_ [cli,spec,flow] $ \u -> void (verifyOrigin u "0.1.1.0" (FromCheckout "ollama-demo"))
  release api "0.1.3.0" "82e4d4c321d8182dc9939a942cbc789d85537b2bc19a8bd97284ede10ac62ac4"
    "5a446f9d94931a4de334c82f3771fa5bbea5b226f4284087f653a8dfbe420f6d"
  release client "0.1.0.0" "edac0535f44b612b598120916f911c9de9d4bbbf6c1ad810a0856437e94272dd"
    "a5071759e9afd8b53cb4ef202fe252e09974fb8fd7c5844d0a97f0d15fa5395a"
  putStrLn "PASS Ollama Demo release origins, component edges, tools and revision controls"
  replacement <- readPlan "evidence/candidate.json"
  (candidate, _) <- target replacement "ollama-api" "lib"
  (_, selected) <- target replacement "ollama-client" "lib"
  edge selected candidate
  let archive = "replacement/ollama-api-0.1.3.0.tar.gz"
      expected = FromArchive archive (pin "de18e30528b27f40c7040d268ad8aaa222453afea787b7f3ab7cdcc630fdcbc5")
      check = verifyOrigin candidate "0.1.3.0" expected
  reject "unexpected source type" (verifyOrigin api "0.1.3.0" expected)
  void check
  void (verifyFile "evidence/candidate.cabal" (pin "70da8e27dc5cfc190e843f90765fde42d04244a7a827b6e392d54f5a9fffde98"))
  original <- B.readFile archive
  (B.appendFile archive (B.singleton 0) >> reject "file digest" check)
    `finally` B.writeFile archive original
  void check
  putStrLn "PASS Ollama same-version replacement, bundled descriptor and changed archive bytes"

secRelease :: Unit -> Unit -> IO ()
secRelease api client = do
  release api "0.1.0.0" "7a48265db0a9e1fa432a58925b8cb22d69418c79848a031af5cd3854f4d9904f"
    "c9629846fba6ed805027540cdc5dc6820f04ad7e3c1740da30824c30b0bf351b"
  release client "0.1.0.0" "5afaf652d9fdf69831f6c9ba45e579044671cf1d38e7723d6c74c7b685ab3976"
    "3de707a123e699a3be1732236c4b572f7a4d0fe025270c76da5068d577bca416"

filing :: FilePath -> IO ()
filing file = do
  p <- readPlan ("evidence" </> file <.> "json")
  (app, mainExe) <- target p "filing-replay" "exe:filing-replay"
  (api, _) <- target p "sec-edgar-api" "lib"
  (client, public) <- target p "sec-edgar-client" "lib"
  (internal, private) <- target p "sec-edgar-client" "lib:client-internal"
  void (verifyOrigin app "0.1.0.0" (FromCheckout "sec-edgar-client/examples/downstream"))
  mapM_ (edge mainExe) [api,client]
  require "direct private dependency" (S.notMember (unitId internal) (depends mainExe))
  edge public internal
  edge private api
  reachable <- either fail pure (closure p (unitId app))
  require "private unit absent from closure" (S.member (unitId internal) reachable)
  require "client disagreement" (origin client == origin internal && packageVersion client == packageVersion internal)
  if file == "filing" then secRelease api client else
    forM_ [(api,"8add567aad7d500335524f9a0f35ea761e9e9bc7"),
           (client,"58b354eee58c0c5c11260df798d261ce42b13418")] $ \(u,rev) -> do
      let url = "https://github.com/black-belt-badger/" ++ packageName u ++ ".git"
      void (verifyOrigin u "0.1.0.0" (FromGit url rev))
      reject "Git revision" (verifyOrigin u "0.1.0.0" (FromGit url (replicate 40 'a')))
  putStrLn ("PASS SEC filing-replay " ++ (if file == "git" then "Git" else "Hackage") ++
            " origins, private boundary and closure")

-- Cabal install stages the input before solving. Pin both the staged path
-- and the digest from the separate original archive.
staged :: FilePath -> String -> String -> IO (Plan, Unit, Unit, Component)
staged dir pkg version = do
  let file = pkg ++ "-" ++ version ++ ".tar.gz"
      original = dir </> file
      copy = dir </> "build/sdist" </> file
  digest <- sha256 <$> B.readFile original
  plan <- readPlan ("evidence" </> dir <.> "json")
  (lib, _) <- target plan pkg "lib"
  (exe, c) <- target plan pkg ("exe:" ++ pkg)
  edge c lib
  forM_ [lib,exe] $ \u -> do
    void (verifyOrigin u version (FromArchive copy digest))
    reject "canonical path" (verifyOrigin u version (FromArchive original digest))
    reject "source digest" (verifyOrigin u version (FromArchive copy (sha256 B.empty)))
  pure (plan,lib,exe,c)

installed :: IO ()
installed = do
  (p,lib,exe,c) <- staged "installed" "origin-probe" "1.0"
  [compiler] <- listDirectory "store"
  let store = "store" </> compiler
  void (verifyReceipt store p (unitId lib))
  receipt <- verifyReceipt store p (unitId exe)
  binary <- verifyBinary (store </> unitId exe) c
  digest <- sha256 <$> B.readFile binary
  void (verifyFile "installed/bin/origin-probe" digest)
  reject "outside expected root" (verifyBinary "empty" c)
  raw <- C.readFile (receiptPath receipt)
  withSystemTempDirectory "receipt" $ \temp -> do
    let root = temp </> compiler
        path = root </> unitId exe </> "cabal-hash.txt"
        check = verifyReceipt root p (unitId exe)
        edit prefix replacement = C.unlines
          [if prefix `isPrefixOf` C.unpack line then C.pack replacement else line | line <- C.lines raw]
    createDirectoryIfMissing True (takeDirectory path)
    reject "cabal-hash.txt" check
    forM_ [("dependencies",edit "deps:" "deps: stale-unit"),
           ("package",edit "pkgid:" "pkgid: unrelated-1.0"),
           ("component",edit "component:" "component: ComponentLib"),
           ("compiler",edit "compilerid:" "compilerid: ghc-9.8.4"),
           ("source",edit "src:" ("src: " ++ show (sha256 B.empty))),
           ("hash",C.init raw), ("missing or repeated",C.empty),
           ("missing or repeated",raw <> C.pack "deps: stale\n")] $
      \(reason,bytes) -> B.writeFile path bytes >> reject reason check
    B.writeFile path raw
    void check
  putStrLn "PASS fresh Cabal install, library and executable receipts, binary and stale receipt controls"

main :: IO ()
main = do
  installed
  ollama
  mapM_ filing ["filing","git"]
  (p,_,_,_) <- staged "demo" "sec-edgar-demo" "0.1.0.0"
  (api,_) <- target p "sec-edgar-api" "lib"
  (client,_) <- target p "sec-edgar-client" "lib"
  secRelease api client
  putStrLn "PASS SEC Demo staged install plan and released dependencies"
