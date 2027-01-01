{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE TupleSections #-}

module Main (main) where

import Build (ComponentInput(..), Destination(..), Input(..), buildViews)
import C4 (c4Source, c4View)
import C4Project (composeC4)
import Components (componentView)
import ComposeDeployment (composeContext, composeDeployment)
import Composition (compose)
import Control.Exception (bracketOnError)
import Control.Monad (unless)
import Data.Aeson (Value, encode, object, (.=))
import qualified Data.ByteString as B
import qualified Data.ByteString.Lazy as L
import Data.Char (isAscii, isAlphaNum, isHexDigit)
import Data.List (isPrefixOf)
import qualified Data.Map.Strict as M
import qualified Data.Set as S
import ImageJoins (imageJoins)
import KubernetesDeployment (kubernetesDeployment)
import Modules (moduleView)
import Pages (pages)
import Publication (Publication(..), Scope(Project, ProjectC4), withPublication)
import System.Directory (canonicalizePath, createDirectory, makeAbsolute, removePathForcibly)
import System.Environment (getArgs)
import System.Exit (die)
import System.FilePath ((</>))
import System.IO (IOMode(ReadMode), withBinaryFile)
import Sequence (sequenceView)
import Svg (renderSvg)
import TerraformDeployment (terraformDeployment)
import Verification.Cabal.Plan

-- The plan names dependency units. Only select a component on a dependency
-- when exactly one component of the recorded dependency kind can match.
data Key = Key UnitId (Maybe String) deriving (Eq, Ord)
data Kind = Library | Executable deriving (Eq, Ord)
data Edge = Edge Key Kind Key deriving (Eq, Ord)
data Node = Node Unit [String]
type Graph = (M.Map Key Node, S.Set Edge)

field :: Kind -> String
field Library = "depends"
field Executable = "exe-depends"

matches :: Kind -> Component -> Bool
matches Library c = componentName c == "lib" || "lib:" `isPrefixOf` componentName c
matches Executable c = "exe:" `isPrefixOf` componentName c

buildGraph :: Plan -> Unit -> Component -> Either String (Key, Graph)
buildGraph plan rootUnit rootComponent =
  (root,) <$> visit M.empty S.empty [(root, rootUnit, [], Just rootComponent)]
  where
    root = Key (unitId rootUnit) (Just (componentName rootComponent))
    visit visited edges [] = Right (visited, edges)
    visit visited edges ((key, unit, candidates, component):pending)
      | M.member key visited = visit visited edges pending
      | otherwise = do
          let children c = [(Library, d) | d <- S.toAscList (depends c)] ++
                           [(Executable, d) | d <- S.toAscList (exeDepends c)]
          references <- traverse resolve (maybe [] children component)
          let nextEdges = S.fromList [Edge key kind child | (kind, (child, _, _, _)) <- references]
          visit (M.insert key (Node unit candidates) visited) (edges <> nextEdges)
                (map snd references ++ pending)
    resolve (kind, ident) = do
      unit <- maybe (Left ("Unknown dependency " ++ ident)) Right (M.lookup ident (units plan))
      let candidates = filter (matches kind) (components unit)
      pure (kind, case candidates of
        [c] -> (Key ident (Just (componentName c)), unit, [], Just c)
        _ -> (Key ident Nothing, unit, S.toAscList (S.fromList (map componentName (components unit))), Nothing))

source :: Origin -> Value
source PreExisting = object ["kind" .= ("pre-existing" :: String)]
source (Checkout _) = object ["kind" .= ("checkout" :: String)]
source (LocalTar _ digest) = object ["kind" .= ("local-tar" :: String), "sha256" .= show digest]
source (Git _ revision digest) =
  object ["kind" .= ("git" :: String), "revision" .= revision, "sha256" .= show digest]
source (Hackage _ digest descriptor) =
  object ["kind" .= ("hackage" :: String), "sha256" .= show digest, "descriptorSha256" .= show descriptor]

outputs :: Plan -> String -> String -> Key -> Graph -> (Value, String)
outputs plan label revision root (nodes, edges) = (index, diagram)
  where
    aliases = M.fromAscList (zip (M.keys nodes) ["n" ++ show n | n <- [1 :: Int ..]])
    alias k = aliases M.! k
    direct = S.fromList [to | Edge from _ to <- S.toAscList edges, from == root]
    indirect = M.keysSet nodes S.\\ S.insert root direct
    node k@(Key ident part) (Node u candidates) =
      object [ "id" .= alias k, "unit" .= ident, "component" .= part
             , "package" .= packageName u, "version" .= packageVersion u
             , "flags" .= unitFlags u, "buildStyle" .= fmap show (buildStyle u)
             , "source" .= source (origin u), "componentCandidates" .= candidates ]
    edge (Edge from kind to) =
      object ["from" .= alias from, "to" .= alias to, "planField" .= field kind]
    index = object
      [ "schema" .= (1 :: Int), "configuration" .= label, "checkoutRevision" .= revision
      , "cabalVersion" .= cabalVersion plan, "compiler" .= compilerId plan
      , "compilerAbi" .= compilerAbi plan, "platform" .= platform plan
      , "root" .= alias root, "nodes" .= [node k n | (k,n) <- M.toAscList nodes]
      , "directEdges" .= map edge (S.toAscList edges)
      , "indirectFromRoot" .= map alias (S.toAscList indirect)
      , "omissions" .= [object ["node" .= alias k, "reason" .= ("ambiguous dependency component" :: String)]
                        | k@(Key _ Nothing) <- M.keys nodes] ]
    -- Display fields come from validated Cabal identifiers, a dotted
    -- version, or the checked configuration argument. No user markup.
    nodeLine (k@(Key _ part), Node u _) = "component \"" ++ packageName u ++ " " ++ packageVersion u ++
      "\\n" ++ maybe "unit only" id part ++ "\" as " ++ alias k ++
      if k == root then " <<selected>>" else ""
    edgeLine (Edge from kind to) = alias from ++ " --> " ++ alias to ++ " : " ++ field kind
    diagram = unlines $ ["@startuml", "title " ++ label ++ " / " ++ compilerId plan] ++
      map nodeLine (M.toAscList nodes) ++ map edgeLine (S.toAscList edges) ++ ["@enduml"]

main :: IO ()
main = do
  args <- getArgs
  case args of
    ["pages", bundle, receipt, assets, destination] -> pages bundle Nothing receipt assets destination
    ["pages", bundle, receipt, assets, destination, "--c4", c4] -> pages bundle (Just c4) receipt assets destination
    ["compose", "--write", project, catalog, artifacts, assets] ->
      publishOverview WriteTree project catalog artifacts assets
    ["compose", "--check", project, catalog, artifacts, assets] ->
      publishOverview CheckTree project catalog artifacts assets
    ["compose", catalog, artifacts, assets, destination] -> compose catalog artifacts assets destination
    ["compose-c4", "--write", project, catalog, artifacts, assets] ->
      publishC4 WriteTree project catalog artifacts assets
    ["compose-c4", "--check", project, catalog, artifacts, assets] ->
      publishC4 CheckTree project catalog artifacts assets
    ["compose-c4", catalog, artifacts, assets, destination] -> composeC4 catalog artifacts assets destination
    "build":"--write":project:recipe:revision:assets:"--":command:arguments ->
      buildViews project recipe revision assets (Versioned WriteTree) command arguments projectView
    "build":"--check":project:recipe:revision:assets:"--":command:arguments ->
      buildViews project recipe revision assets (Versioned CheckTree) command arguments projectView
    "build":project:recipe:revision:assets:destination:"--":command:arguments ->
      buildViews project recipe revision assets (Fresh destination) command arguments projectView
    ["render", assets, view, destination] -> renderSvg assets view destination
    ["sequence", transcript, revision, run, destination] -> do
      (evidence, sequenceSource) <- sequenceView transcript revision run
      writeOutputs destination evidence [("sequence.puml", diagram) | Just diagram <- [sequenceSource]]
    [file, project, name, component, configuration, revision, destination] -> do
      (plan, unit, selected) <- selection file project name component configuration revision
      (root, graph) <- either die pure (buildGraph plan unit selected)
      writeView destination "dependencies.puml" (outputs plan configuration revision root graph)
    ["modules", file, project, name, component, configuration, revision, inventory, records, destination] -> do
      (plan, unit, _) <- selection file project name component configuration revision
      moduleView plan unit component configuration revision inventory records >>= writeView destination "modules.puml"
    _ -> die ("Usage: plan-diagrams PLAN PROJECT_ROOT PACKAGE COMPONENT CONFIGURATION CHECKOUT_SHA NEW_OUTPUT_DIR\n" ++
              "       plan-diagrams modules PLAN PROJECT_ROOT PACKAGE COMPONENT CONFIGURATION CHECKOUT_SHA INVENTORY CAPTURES NEW_OUTPUT_DIR\n" ++
              "       plan-diagrams sequence TRANSCRIPT CHECKOUT_SHA RUN NEW_OUTPUT_DIR\n" ++
              "       plan-diagrams render ASSET_DIR VIEW_DIR NEW_OUTPUT_DIR\n" ++
              "       plan-diagrams build PROJECT_ROOT RECIPE CHECKOUT_SHA ASSET_DIR NEW_OUTPUT_DIR -- COMMAND [ARG ...]\n" ++
              "       plan-diagrams build (--write | --check) PROJECT_ROOT RECIPE CHECKOUT_SHA ASSET_DIR -- COMMAND [ARG ...]\n" ++
              "       plan-diagrams compose CATALOG ARTIFACT_ROOT ASSET_DIR NEW_OUTPUT_DIR\n" ++
              "       plan-diagrams compose (--write | --check) PROJECT_ROOT CATALOG ARTIFACT_ROOT ASSET_DIR\n" ++
              "       plan-diagrams compose-c4 CATALOG ARTIFACT_ROOT ASSET_DIR NEW_OUTPUT_DIR\n" ++
              "       plan-diagrams compose-c4 (--write | --check) PROJECT_ROOT CATALOG ARTIFACT_ROOT ASSET_DIR\n" ++
              "       plan-diagrams pages PROJECT_BUNDLE VISIBILITY_RECEIPT ASSET_DIR NEW_SITE_DIR [--c4 C4_BUNDLE]")

publishOverview :: Publication -> FilePath -> FilePath -> FilePath -> FilePath -> IO ()
publishOverview mode project catalog artifacts assets = do
  root <- canonicalizePath project
  withPublication Project mode root (compose catalog artifacts assets)

publishC4 :: Publication -> FilePath -> FilePath -> FilePath -> FilePath -> IO ()
publishC4 mode project catalog artifacts assets = do
  root <- canonicalizePath project
  withPublication ProjectC4 mode root (composeC4 catalog artifacts assets)

projectView :: FilePath -> FilePath -> String -> Input -> FilePath -> IO ()
projectView project captures revision input destination = case input of
  Dependencies component ->
    withComponent component $ \plan unit selected configuration _ -> do
      (root, graph) <- either die pure (buildGraph plan unit selected)
      writeView destination "dependencies.puml" (outputs plan configuration revision root graph)
  Modules component inventory records ->
    withComponent component $ \plan unit _ configuration componentName' ->
      moduleView plan unit componentName' configuration revision (captures </> inventory) (captures </> records) >>=
        writeView destination "modules.puml"
  Sequence transcript run -> do
    (evidence, source') <- sequenceView (captures </> transcript) revision run
    writeOutputs destination evidence [("sequence.puml", diagram) | Just diagram <- [source']]
  C4 view sourceCapture -> do
    (evidence, source') <- c4View view revision (fmap (\(file, run) -> (captures </> file, run)) sourceCapture)
    writeOutputs destination evidence [(c4Source view ++ ".puml", diagram) | Just diagram <- [source']]
  Components sourceCapture -> do
    (evidence, diagram) <- componentView revision (fmap (\(file, run, executable) -> (captures </> file, run, executable)) sourceCapture)
    writeOutputs destination evidence [("c4-components.puml", source') | Just source' <- [diagram]]
  ComposeDeployment file scope -> do
    (evidence, diagram) <- composeDeployment (captures </> file) revision scope
    writeOutputs destination evidence [("c4-compose.puml", source') | Just source' <- [diagram]]
  ComposeContext sourceCapture -> do
    (evidence, diagram) <- composeContext revision (fmap (\(file, scope) -> (captures </> file, scope)) sourceCapture)
    writeOutputs destination evidence [("c4-context.puml", source') | Just source' <- [diagram]]
  KubernetesDeployment file scope -> do
    (evidence, diagram) <- kubernetesDeployment (captures </> file) revision scope
    writeOutputs destination evidence [("c4-kubernetes.puml", source') | Just source' <- [diagram]]
  TerraformDeployment file scope -> do
    (evidence, diagram) <- terraformDeployment (captures </> file) revision scope
    writeOutputs destination evidence [("c4-terraform.puml", source') | Just source' <- [diagram]]
  ImageJoins file receipts scope buildConfig -> do
    (evidence, diagram) <- imageJoins (captures </> file) (captures </> receipts) revision scope buildConfig
    writeOutputs destination evidence [("c4-image-joins.puml", source') | Just source' <- [diagram]]
  where
    withComponent (ComponentInput file name component configuration) action = do
      (plan, unit, selected) <- selection (captures </> file) project name component configuration revision
      action plan unit selected configuration component

selection :: FilePath -> FilePath -> String -> String -> String -> String -> IO (Plan, Unit, Component)
selection file project name component configuration revision = do
  let safe ch = isAscii ch && (isAlphaNum ch || ch `elem` ("-_.+" :: String))
  unless (not (null configuration) && all safe configuration) (die "Invalid configuration label")
  unless (length revision == 40 && all isHexDigit revision) (die "Expected a full checkout Git revision")
  projectRoot <- makeAbsolute project
  bytes <- withBinaryFile file ReadMode $ \handle -> B.hGet handle (8 * 1024 * 1024 + 1)
  unless (B.length bytes <= 8 * 1024 * 1024) (die "Cabal plan exceeds 8 MiB")
  plan <- either die pure (decodePlanAt projectRoot bytes)
  (unit, selected) <- either die pure (select plan name component)
  pure (plan, unit, selected)

writeView :: FilePath -> FilePath -> (Value, String) -> IO ()
writeView destination filename (evidence, plantuml) = writeOutputs destination evidence [(filename, plantuml)]

writeOutputs :: FilePath -> Value -> [(FilePath, String)] -> IO ()
writeOutputs destination evidence sources =
  bracketOnError (createDirectory destination) (const (removePathForcibly destination)) $ \_ -> do
    L.writeFile (destination </> "evidence.json") (encode evidence <> "\n")
    mapM_ (\(filename, plantuml) -> writeFile (destination </> filename) plantuml) sources
