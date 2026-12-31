{-# LANGUAGE OverloadedStrings #-}

module Modules (moduleView) where

import Control.Monad (forM_, unless)
import Data.Aeson (FromJSON(..), Value, eitherDecodeStrict', object, withObject, (.:), (.=))
import qualified Data.ByteString as B
import Data.Char (isAscii, isAlphaNum, isControl, isUpper, ord)
import Data.List (sort, sortOn)
import qualified Data.Map.Strict as M
import qualified Data.Set as S
import qualified Data.Text as T
import qualified Data.Text.Encoding as UTF8
import Numeric (showHex)
import System.Directory (listDirectory)
import System.FilePath ((</>))
import System.IO (IOMode(ReadMode), withBinaryFile)
import Verification.Cabal.Plan (Plan, Unit, compilerId, unitId, unitFlags, platform, packageName, packageVersion)

data Key = Key String String deriving (Eq, Ord)
data Site = Site Int Int deriving (Eq, Ord)
data Import = Import Key [Maybe Site]
data Record = Record Int String String String Key [Import]
data Edge = Edge Key Key [Maybe Site]

instance FromJSON Site where
  parseJSON = withObject "import position" $ \o -> do
    line <- o .: "line"
    column <- o .: "column"
    unless (line > 0 && column > 0) (fail "Expected positive import coordinates")
    pure (Site line column)

instance FromJSON Import where
  parseJSON = withObject "import" $ \o ->
    Import <$> (Key <$> o .: "unit" <*> o .: "module") <*> o .: "sites"

instance FromJSON Record where
  parseJSON = withObject "module capture" $ \o ->
    Record <$> o .: "schema" <*> o .: "compiler" <*> o .: "configuration"
           <*> o .: "checkoutRevision" <*> (Key <$> o .: "unit" <*> o .: "module") <*> o .: "imports"

ensure :: Bool -> String -> IO ()
ensure ok message = unless ok (fail message)

readBounded :: Int -> FilePath -> IO B.ByteString
readBounded limit path = withBinaryFile path ReadMode $ \handle -> do
  bytes <- B.hGet handle (limit + 1)
  ensure (B.length bytes <= limit) ("Module input exceeds size limit: " ++ path)
  pure bytes

validName :: String -> Bool
validName = all part . T.splitOn "." . T.pack
  where
    part text = case T.uncons text of
      Just (first, rest) -> isUpper first && T.all (\c -> isAlphaNum c || c == '_' || c == '\'') rest
      _ -> False

validUnit :: String -> Bool
validUnit unit = not (null unit) && all (\c -> not (isControl c) && c /= '/' && c /= '\\') unit

unique :: Ord a => [a] -> Bool
unique xs = length xs == S.size (S.fromList xs)

moduleView :: Plan -> Unit -> String -> String -> String -> FilePath -> FilePath -> IO (Value, String)
moduleView plan unit component configuration revision inventory records = do
  bytes <- readBounded (256 * 1024) inventory
  names <- either (const (fail "Module inventory must be UTF-8")) (pure . map T.unpack . T.lines) $
    UTF8.decodeUtf8' bytes
  ensure (all validName names && unique names) "Module inventory contains invalid or repeated names"
  files <- sort <$> listDirectory records
  let expected = sort (map (++ ".json") names)
  ensure (files == expected) $
    "Capture files differ from inventory. Missing " ++ show (S.toAscList (S.fromList expected S.\\ S.fromList files))
    ++ ", unexpected " ++ show (S.toAscList (S.fromList files S.\\ S.fromList expected))
  let home = unitId unit
      observed = S.fromList (map (Key home) names)
  edges <- fmap concat $ traverse (\name -> do
    let path = records </> name ++ ".json"
    record <- readBounded (2 * 1024 * 1024) path
    Record schema compiler config rev key imports <-
      either (fail . ((path ++ ": ") ++)) pure (eitherDecodeStrict' record)
    ensure (schema == 1 && compiler == compilerId plan && config == configuration &&
            rev == revision && key == Key home name)
      ("Capture does not match the selected unit, module, compiler, revision or configuration: " ++ path)
    let targets = [target | Import target _ <- imports]
    ensure (unique targets) ("Duplicate target in module capture: " ++ path)
    forM_ imports $ \(Import target@(Key targetUnit targetName) sites) -> do
      ensure (validUnit targetUnit && validName targetName && not (null sites)) ("Invalid import in " ++ path)
      ensure (targetUnit /= home || S.member target observed) $
        "Missing compiler capture for an imported home module: " ++ targetName
    pure [Edge key target (sort sites) | Import target sites <- sortOn (\(Import target _) -> target) imports])
    (sort names)
  pure (render plan unit component configuration revision observed edges)

render :: Plan -> Unit -> String -> String -> String -> S.Set Key -> [Edge] -> (Value, String)
render plan unit component configuration revision observed edges = (index, diagram)
  where
    nodes = observed <> S.fromList [to | Edge _ to _ <- edges]
    aliases = M.fromAscList (zip (S.toAscList nodes) ["m" ++ show n | n <- [1 :: Int ..]])
    alias k = aliases M.! k
    node k@(Key owner name) =
      object ["id" .= alias k, "unit" .= owner, "module" .= name, "captured" .= S.member k observed]
    position (Site line column) = object ["line" .= line, "column" .= column]
    edge (Edge from to places) =
      object ["from" .= alias from, "to" .= alias to, "sites" .= map (fmap position) places]
    index = object
      [ "schema" .= (1 :: Int), "kind" .= ("compiler-module-imports" :: String)
      , "configuration" .= configuration, "checkoutRevision" .= revision
      , "compiler" .= compilerId plan, "platform" .= platform plan
      , "package" .= packageName unit, "version" .= packageVersion unit
      , "unit" .= unitId unit, "component" .= component, "flags" .= unitFlags unit
      , "nodes" .= map node (S.toAscList nodes), "directImports" .= map edge edges ]
    diagram = unlines $ ["@startuml", "title " ++ configuration ++ " / " ++ compilerId plan] ++
      map nodeLine (S.toAscList nodes) ++ map edgeLine edges ++ ["@enduml"]
    nodeLine k@(Key owner name) =
      "component \"" ++ label name ++ "\\n" ++ label owner ++ "\" as " ++ alias k ++
      if S.member k observed then "" else " <<external>>"
    edgeLine (Edge from to _) = alias from ++ " --> " ++ alias to
    label = concatMap (\c -> if isAscii c && (isAlphaNum c || c `elem` ("-_.+'" :: String))
                           then [c] else "[U+" ++ showHex (ord c) "]")
