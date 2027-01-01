{-# LANGUAGE OverloadedStrings #-}

module Components (componentView) where

import C4 (c4Include, macro, quoted, relationship)
import Control.Monad (unless)
import Data.Aeson (FromJSON(..), Value, object, withObject, (.:), (.=))
import Data.Aeson.Types (Pair, parseEither)
import qualified Data.ByteString as B
import qualified Data.Map.Strict as M
import qualified Data.Set as S
import System.IO (IOMode(ReadMode), withBinaryFile)
import System.IO.Error (catchIOError)
import Verification.Cabal.JSON (uniqueJSON)
import Verification.Diagrams.Wiring (wiringLabel)

data Capture = Capture Int String String String [Entry] [Link]
data Entry = Entry String Site
data Link = Link String String Site
data Site = Site String Int Int

instance FromJSON Capture where
  parseJSON = withObject "component wiring capture" $ \o ->
    Capture <$> o .: "schema" <*> o .: "revision" <*> o .: "run" <*> o .: "executable"
      <*> o .: "components" <*> o .: "links"

instance FromJSON Entry where
  parseJSON = withObject "wired component" $ \o -> Entry <$> o .: "name" <*> o .: "site"

instance FromJSON Link where
  parseJSON = withObject "component connection" $ \o -> Link <$> o .: "from" <*> o .: "to" <*> o .: "site"

instance FromJSON Site where
  parseJSON = withObject "wiring source site" $ \o -> Site <$> o .: "module" <*> o .: "line" <*> o .: "column"

componentView :: String -> Maybe (FilePath, String, String) -> IO (Value, Maybe String)
componentView revision Nothing = pure (object
  (common revision ++ ["components" .= ([] :: [Value]), "relationships" .= ([] :: [Value]),
    "omissions" .= [object ["reason" .= ("no-explicit-component-wiring" :: String)]]]), Nothing)
componentView revision (Just (file,run,executable)) = do
  bytes <- withBinaryFile file ReadMode (\handle -> B.hGet handle (128 * 1024 + 1))
    `catchIOError` \_ -> fail "Cannot read required component wiring capture"
  unless (B.length bytes <= 128 * 1024) (fail "Component wiring capture exceeds 128 KiB")
  Capture schema captured observed program components links <-
    either (const (fail "Invalid component wiring capture")) pure (uniqueJSON bytes >>= parseEither parseJSON)
  unless (schema == 1 && captured == revision && observed == run && program == executable &&
          all wiringLabel [run,executable])
    (fail "Component wiring does not match the requested checkout, run or executable")
  let names = [name | Entry name _ <- components]
      connection (Link from to _) = (from,to)
      validSite (Site name line column) = wiringLabel name && line > 0 && column > 0
  unless (not (null names) && length names <= 32 && length names == S.size (S.fromList names) &&
          all (\(Entry name location) -> wiringLabel name && validSite location) components &&
          all (\(Link _ _ location) -> validSite location) links && map connection links == zip names (drop 1 names))
    (fail "Invalid or unsupported component wiring")
  let aliases = M.fromList (zip names ["c" ++ show n | n <- [1 :: Int ..]])
      alias name = aliases M.! name
      siteValue (Site name line column) = object ["module" .= name, "line" .= line, "column" .= column]
      entry (Entry name location) = object ["id" .= name,"alias" .= alias name,"assembledAt" .= siteValue location]
      edge (Link from to location) = object ["from" .= from,"to" .= to,"kind" .= ("in-process-handoff" :: String),
                                             "connectedAt" .= siteValue location]
      diagram = unlines (["@startuml",c4Include "c4-components","title " ++ executable ++ " / " ++ run,
        macro "Container_Boundary" ["app",quoted executable] ++ " {"] ++
        [macro "Component" [alias name,quoted name,quoted "Haskell"] | name <- names] ++ ["}"] ++
        [relationship (alias from) (alias to) "Passes result to" "In-process wiring" | Link from to _ <- links] ++ ["@enduml"])
  pure (object (common revision ++ ["run" .= run, "executable" .= executable,"components" .= map entry components,
      "relationships" .= map edge links,"omissions" .= ([] :: [Value])]), Just diagram)

common :: String -> [Pair]
common revision = ["schema" .= (1 :: Int),"kind" .= ("c4-components" :: String),
                   "scope" .= ("in-process-wiring" :: String),"checkoutRevision" .= revision]
