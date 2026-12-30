{-# LANGUAGE DeriveGeneric #-}
module Report where

import Data.Aeson (ToJSON, encode)
import qualified Data.ByteString.Lazy.Char8 as B
import Data.Char (isAscii, isAlphaNum, isDigit, toLower)
import Data.List (intercalate, isPrefixOf, nub, sort, stripPrefix, tails)
import qualified Data.Map.Strict as M
import GHC.Generics (Generic)

type URL = String

-- Only GitHub identifiers appear in reports. Never copy titles, body text
-- or API diagnostics, even from a public issue.
repoPart :: Char -> Bool
repoPart c = isAscii c && (isAlphaNum c || c `elem` "-_.")

issueParts :: URL -> Maybe (String, String, String)
issueParts s = do
  path <- stripPrefix "https://github.com/" s
  let (org, rest) = span repoPart path
  (repo, suffix) <- span repoPart <$> stripPrefix "/" rest
  n <- stripPrefix "/issues/" suffix
  if all (\x -> not (null x) && x /= "." && x /= "..") [org,repo,n] &&
     all isDigit n && take 1 n /= "0"
    then Just (org,repo,n) else Nothing

-- The tracker ledger uses one GitHub URL per status row.
links :: String -> [(URL, String)]
links body =
  [ (url, label)
  | line <- lines body
  , let label = case reverse (words (map toLower line)) of
          x : "·" : _ | x == "open" || x == "closed" -> x
          _ -> ""
  , suffix <- tails line, "https://github.com/" `isPrefixOf` suffix
  , let url = takeWhile (\c -> repoPart c || c == '/' || c == ':') suffix
  , Just _ <- [issueParts url] ]

data State = Open | Completed | NotPlanned deriving (Eq, Show, Generic)
instance ToJSON State

data Evidence = Evidence
  { pullRequest :: URL, commit :: URL, pushRuns :: [(URL,String)] }
  deriving (Eq, Show, Generic)
instance ToJSON Evidence

data Issue = Issue
  { identity :: String, address :: URL, state :: State
  , parentId :: Maybe String, evidence :: Maybe Evidence }
  deriving (Eq, Show)

data Entry = Entry
  { issue :: URL, status :: State, review :: [String]
  , delivery :: String, receipts :: Maybe Evidence }
  deriving (Eq, Show, Generic)
instance ToJSON Entry

data Report = Report
  { tracker :: URL, completed :: Int, total :: Int, open :: Int, notPlanned :: Int
  , nativeClosed :: Int, children :: [Entry], references :: [Entry] }
  deriving (Eq, Show, Generic)
instance ToJSON Report

verdict :: Maybe Evidence -> String
verdict Nothing = "missing merge evidence"
verdict (Just (Evidence _ _ runs))
  | null runs = "missing push CI"
  | all (== "SUCCESS") results = "green push CI"
  | any (\s -> s /= "SUCCESS" && s /= "PENDING") results = "push CI not green"
  | otherwise = "pending push CI"
  where results = map snd runs

summarize :: Issue -> (Int,Int) -> [(URL,String)] -> [Issue] -> [Issue] -> Either String Report
summarize root native labels direct related = do
  ds <- unique direct
  rs <- unique related
  let count st = length (filter ((== st) . state) (M.elems ds))
      remaining = M.delete (identity root) (M.difference rs ds)
      row candidate i =
        let stale = ["stale label" | (url,l) <- labels, url == address i, not (null l),
                     (l == "open") /= (state i == Open)]
            relation = case parentId i of
              _ | not candidate -> []
              Nothing -> ["unlinked reference"]
              Just p | M.member p ds -> ["nested"]
                     | otherwise -> ["other parent"]
            ev = if state i == Completed then evidence i else Nothing
        in Entry (address i) (state i) (nub (relation ++ stale))
             (if state i == Completed then verdict ev else "not assessed") ev
  -- GitHub's subIssuesSummary.completed includes closures as not planned.
  if native /= (count Completed + count NotPlanned,M.size ds)
    then Left "native progress differs from direct issue states"
    else Right $ Report (address root) (count Completed) (M.size ds) (count Open)
      (count NotPlanned) (fst native) (map (row False) (M.elems ds)) (map (row True) (M.elems remaining))
  where
    unique xs = let m = M.fromList [(identity i,i) | i <- xs]
                in if all (\i -> M.lookup (identity i) m == Just i) xs
                   then Right m else Left "inconsistent issue snapshots"

markdown :: Report -> String
markdown r = unlines $
  [ "# [Rollout](" ++ tracker r ++ ")"
  , ""
  , show (completed r) ++ "/" ++ show (total r) ++ " completed · " ++
    show (open r) ++ " open · " ++ show (notPlanned r) ++ " closed as not planned"
  , ""
  , "GitHub counts " ++ show (nativeClosed r) ++ " closed direct children, including closures as not planned."
  , "A green push covers the linked merge only. Consumer adoption needs its own evidence."
  , ""
  , show (length (references r)) ++ " outside the count · " ++
    show (length (filter (not . null . review) rows)) ++ " stale labels · " ++
    show (length [e | e <- rows, status e == Completed, delivery e /= "green push CI"]) ++
    " completed without confirmed green push CI"
  ] ++ section "Open" (filter ((== Open) . status) rows)
    ++ section "Review outside the count" (references r)
    ++ section "Closed and evidence" (filter ((/= Open) . status) rows)
  where
    rows = children r
    section heading xs = ["","## " ++ heading,""] ++ map render xs
    name url = case issueParts url of
      Just (org,repo,n) -> org ++ "/" ++ repo ++ "#" ++ n
      Nothing -> url
    render e = "- [" ++ name (issue e) ++ "](" ++ issue e ++ ") · " ++
      intercalate " · " ([show (status e)] ++ review e ++ [delivery e]) ++
      case receipts e of
        Nothing -> ""
        Just a -> " · [PR](" ++ pullRequest a ++ ") · [commit](" ++ commit a ++ ")" ++
          concat [" · [" ++ result ++ "](" ++ url ++ ")" | (url,result) <- sort (pushRuns a)]

json :: Report -> String
json r = B.unpack (encode r) ++ "\n"
