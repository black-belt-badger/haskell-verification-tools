{-# LANGUAGE DeriveGeneric #-}
module Inventory
  ( Key(..), Category(..), Review(..), Record(..), Inventory(..)
  , inventory, render, parse, compareWith, summary
  ) where

import Data.Aeson (FromJSON(..), Options, ToJSON, defaultOptions, eitherDecodeStrict',
                   encode, genericParseJSON, rejectUnknownFields)
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as C
import qualified Data.ByteString.Lazy as L
import Data.Char (isSpace)
import Data.List (intercalate, sort)
import qualified Data.Map.Strict as M
import GHC.Generics (Generic)

-- A location is navigation, never an allowance. Two identical calls on one
-- line still contribute two occurrences.
data Key = Key { artifact :: String, path :: FilePath, caller :: String
               , phase :: String, invocation :: String }
  deriving (Eq, Ord, Show, Generic)

data Category = Source | Mandatory | Shipped | Installed | Peer | Historical
              | Manifest | Documented
  deriving (Eq, Ord, Show, Generic)

data Review = Review { owner :: String, reason :: String, reproducer :: String
                     , reviewTrigger :: String }
  deriving (Eq, Show, Generic)

data Record = Record { key :: Key, count :: Int, locations :: [Int]
                     , category :: Category, exception :: Maybe Review }
  deriving (Eq, Show, Generic)

data Header = Header { version :: Int, archives :: [String] } deriving (Show, Generic)
data Inventory = Inventory [String] (M.Map Key Record) deriving Show

instance ToJSON Key
instance ToJSON Category
instance ToJSON Review
instance ToJSON Record
instance ToJSON Header
instance FromJSON Category
instance FromJSON Key where parseJSON = genericParseJSON strict
instance FromJSON Review where parseJSON = genericParseJSON strict
instance FromJSON Record where parseJSON = genericParseJSON strict
instance FromJSON Header where parseJSON = genericParseJSON strict

strict :: Options
strict = defaultOptions { rejectUnknownFields = True }

inventory :: [String] -> [(Key, Int)] -> Inventory
inventory labels hits = Inventory (sort labels) (M.mapWithKey row grouped)
  where
    grouped = M.fromListWith (++) [(k,[n]) | (k,n) <- hits]
    row k ns = Record k (length ns) (sort ns) (classify k) Nothing

classify :: Key -> Category
classify k
  | artifact k /= "git" && phase k == "source" = Shipped
  | phase k == "source" = Source
  | phase k == "documentation" = Documented
  | phase k == "manifest" = Manifest
  | phase k == "runtime" = Installed
  | otherwise = Mandatory

render :: Inventory -> L.ByteString
render (Inventory labels rows) =
  L.concat [line <> L.singleton 10 | line <- encode (Header 1 labels) : map encode (M.elems rows)]

parse :: B.ByteString -> Either String Inventory
parse bytes = case C.lines bytes of
  [] -> Left "missing baseline header"
  first:rest -> do
    Header v labels <- eitherDecodeStrict' first
    require (v == 1) "unsupported baseline version"
    require (labels == M.keys (M.fromList [(x,()) | x <- labels])) "expected unique sorted archive labels"
    rows <- traverse eitherDecodeStrict' rest
    let table = M.fromList [(key r,r) | r <- rows]
    require (length rows == M.size table) "duplicate baseline key"
    mapM_ validate rows
    pure (Inventory labels table)
  where
    require ok msg = if ok then Right () else Left msg
    validate r = do
      let k = key r
      require (count r > 0 && count r == length (locations r) && all (>0) (locations r))
        ("invalid count or locations for " ++ show k)
      case (category r, exception r) of
        (c, Just (Review o why how trigger)) | c `elem` [Peer, Historical] ->
          require (all (any (not . isSpace)) [o,why,how,trigger])
            ("incomplete exception for " ++ show k)
        (c, Nothing) | c == classify k || (c == Installed && classify k == Mandatory) -> Right ()
        _ -> Left ("invalid classification or missing exception metadata for " ++ show k)

-- First bind the proposed policy to the actual tree. Then compare it with
-- the protected policy, so a change cannot enlarge its own budget.
compareWith :: Maybe Inventory -> Inventory -> Inventory -> (Inventory, [String])
compareWith base (Inventory labels proposed) (Inventory supplied actual) =
  (Inventory supplied (M.mapWithKey annotate actual), header ++ concatMap diff keys)
  where
    keys = M.keys (M.union proposed actual)
    header = ["archive labels expected " ++ show labels ++ ", supplied " ++ show supplied | labels /= supplied]
          ++ ["archive coverage changed from target " ++ show old ++ " to " ++ show labels
             | Just (Inventory old _) <- [base], old /= labels]
    annotate k r = case M.lookup k proposed of
      Just p -> r { category = category p, exception = exception p }
      Nothing -> r
    diff k =
      let expected = M.lookup k proposed
          observed = M.lookup k actual
          amount = maybe 0 count
          location = maybe [] locations (case observed of Just r -> Just r; _ -> expected)
          message why = why ++ " " ++ artifact k ++ " " ++ show (path k) ++ ":" ++ show (take 5 location)
                     ++ " " ++ phase k ++ "/" ++ caller k ++ " " ++ show (take 180 (invocation k))
          delta = amount observed - amount expected
          mismatch = [message ((if delta > 0 then "added" else "stale") ++
                       " (expected " ++ show (amount expected) ++ ", found " ++ show (amount observed) ++ ")")
                     | delta /= 0]
          enlarged = [message "not approved by target" |
                      Just (Inventory _ old) <- [base], Just p <- [expected],
                      case M.lookup k old of
                        Nothing -> True
                        Just t -> count p > count t || category p /= category t || exception p /= exception t]
      in mismatch ++ enlarged

summary :: Inventory -> String
summary (Inventory labels rows) = intercalate " | " (map describe ("git":labels))
  where
    describe label = label ++ ": " ++ if M.null counts then "no findings" else
      intercalate ", " [show c ++ "=" ++ show n | (c,n) <- M.toAscList counts]
      where
        counts = M.fromListWith (+) [(category r,count r) | r <- M.elems rows, artifact (key r) == label]
