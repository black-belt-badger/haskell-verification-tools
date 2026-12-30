{-# LANGUAGE OverloadedStrings #-}
module Main (main) where

import Control.Exception (IOException, try)
import Control.Monad (unless)
import Data.Aeson
import Data.Aeson.Types (parseEither)
import Data.List (isInfixOf)
import GitHub (collect, pages, parseIssue)
import Report
import System.Timeout (timeout)

check :: String -> Bool -> IO ()
check label ok = unless ok (fail label)

url :: Int -> String
url n = "https://github.com/example/public/issues/" ++ show n

public :: Value
public = object ["visibility" .= String "PUBLIC"]

fixture :: Int -> Bool -> [Value] -> Value
fixture n done events = object
  [ "repository" .= public, "url" .= url n, "id" .= show n, "parent" .= Null
  , "state" .= String (if done then "CLOSED" else "OPEN")
  , "stateReason" .= String (if done then "COMPLETED" else "REOPENED")
  , "timelineItems" .= object ["nodes" .= events] ]

-- Fake both paginated connections and the lookups of additional references.
snapshot :: Int -> Bool -> String -> IO Value
snapshot done backwards q = do
  let size = if done == 28 then 41 else 50
      row n = fixture n (n <= 28 || (n >= 42 && n <= 49) || (n == 50 && done == 37)) []
      rows = map row [1..size]
      ordered = if backwards then reverse rows else rows
      page xs more = object ["nodes" .= xs, "pageInfo" .= object
        ["hasNextPage" .= more, "endCursor" .= String "next"]]
      next = isInfixOf "after:" q
      link repo u = object ["source" .= object ["__typename" .= String "Issue",
        "url" .= (u :: String), "repository" .= repo]]
      hidden = link (object ["visibility" .= String "PRIVATE"]) "SYNTHETIC_HIDDEN"
      body = unlines $ [url 1 ++ " · open",url 2 ++ " · open"] ++ map url (42:[42..49])
      header = object ["repository" .= public,"id" .= String "root","url" .= url 100,
        "state" .= String "OPEN","stateReason" .= Null,"parent" .= Null,"body" .= body,
        "updatedAt" .= String "fixed","subIssuesSummary" .= object ["completed" .= done,"total" .= size]]
      result
        | isInfixOf "subIssues(" q = object ["subIssues" .=
            if next then page (drop 25 ordered) False else page (take 25 ordered) True]
        | isInfixOf "CROSS_REFERENCED_EVENT" q = object ["timelineItems" .=
            if next then page [link public (url 50)] False else page [hidden,link public (url 42)] True]
        | isInfixOf "subIssuesSummary" q = header
        | otherwise = case [n | n <- [42..50], isInfixOf ("number:" ++ show n ++ ")") q] of
            [n] -> row n
            _ -> Null
  pure $ object ["data" .= object ["repository" .= object
    ["visibility" .= String "PUBLIC", "issue" .= result]]]

receipt :: String -> String -> Value
receipt sha result =
  let suite = object ["commit" .= object ["oid" .= sha],"conclusion" .= result,
                      "workflowRun" .= object ["event" .= String "push","url" .= String "run"]]
      merge = object ["oid" .= replicate 40 'a',"url" .= String "commit",
        "checkSuites" .= object ["pageInfo" .= object ["hasNextPage" .= False],"nodes" .= [suite]]]
      pr = object ["__typename" .= String "PullRequest","repository" .= public,
        "merged" .= True,"url" .= String "pr","mergeCommit" .= merge]
  in fixture 1 True [object ["closer" .= pr]]

tests :: IO ()
tests = do
  let run done rev = collect (snapshot done rev) (url 100) >>= either fail pure
  a <- run 28 False
  b <- run 28 True
  check "stable ordering" (markdown a == markdown b && json a == json b)
  check "original counts" (completed a == 28 && total a == 41 && open a == 13)
  check "candidate statuses" (length (references a) == 9 &&
    length (filter ((== Completed) . status) (references a)) == 8)
  check "labels" (length (filter (not . null . review) (children a)) == 2)
  check "no private data" (not (isInfixOf "SYNTHETIC_HIDDEN" (markdown a ++ json a)))
  c <- run 36 False
  d <- run 37 False
  check "reconciled" (completed c == 36 && total c == 50 && null (references c))
  check "subsequent closure" (completed d == 37 && total d == 50 && markdown c /= markdown d)
  putStrLn "PASS 28/41 + 8 closed and 1 open reference -> 36/50 -> 37/50"
  let root = Issue "tracker" (url 100) Open Nothing Nothing
      item n st p = Issue (show n) (url n) st p Nothing
      direct = [item 1 Open Nothing,item 2 NotPlanned Nothing]
      others = [item 3 Completed (Just "1"),item 4 Open (Just "elsewhere"),item 5 Open Nothing]
  r <- either fail pure (summarize root (1,2) [] (direct ++ direct) others)
  check "nested and unrelated" (notPlanned r == 1 && open r == 1 &&
    map review (references r) == [["nested"],["other parent"],["unlinked reference"]])
  check "native includes not planned" (completed r == 0 && nativeClosed r == 1)
  check "native mismatch" (case summarize root (1,3) [] direct [] of Left _ -> True; _ -> False)
  let verify sha result expected = do
        Right (Just i) <- pure (parseEither parseIssue (receipt (replicate 40 sha) result))
        check expected (verdict (evidence i) == expected)
  verify 'b' "SUCCESS" "missing push CI"
  verify 'a' "SUCCESS" "green push CI"
  verify 'a' "PENDING" "pending push CI"
  verify 'a' "FAILURE" "push CI not green"
  check "missing evidence" (verdict Nothing == "missing merge evidence")
  let broken _ = pure $ object ["errors" .= [String "SYNTHETIC_HIDDEN"]]
  Left _ <- try (collect broken (url 100)) :: IO (Either IOException (Either String Report))
  let private = object ["repository" .= object ["visibility" .= String "PRIVATE"],
                        "id" .= String "SYNTHETIC_HIDDEN"]
      secret q
        | isInfixOf "subIssues(" q = pure $ object ["data" .= object ["repository" .= object
            ["visibility" .= String "PUBLIC","issue" .= object ["subIssues" .= object
              ["nodes" .= [private],"pageInfo" .= object ["hasNextPage" .= False,"endCursor" .= Null]]]]]]
        | otherwise = snapshot 28 False q
  Left _ <- try (collect secret (url 100)) :: IO (Either IOException (Either String Report))
  let repeated _ = case object ["nodes" .= ([] :: [Value]), "pageInfo" .=
        object ["hasNextPage" .= True,"endCursor" .= String "loop"]] of
          Object o -> pure o
          _ -> fail "expected object"
  Left _ <- try (pages repeated) :: IO (Either IOException [Value])
  putStrLn "PASS pagination, privacy, labels, hierarchy, partial data and exact push evidence"

main :: IO ()
main = timeout 5000000 tests >>= maybe (fail "offline suite timed out") pure
