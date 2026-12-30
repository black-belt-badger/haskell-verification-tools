-- External consumer for #47. The local package policy belongs to Hekate.
module Main (main) where

import Control.Exception (IOException, try)
import Control.Monad (forM_, unless)
import Data.List (isInfixOf, sort)
import qualified Data.Map.Strict as M
import System.Directory (canonicalizePath)
import System.FilePath ((</>))
import System.IO.Error (ioeGetFileName, isDoesNotExistError)
import Verification.Cabal.Origin
import Verification.Cabal.Plan

expected :: [String]
expected = ["hekate-client", "hekate-server", "hekate-shared"]

localPackages :: Plan -> [String]
localPackages plan = sort [packageName u | u <- M.elems (units plan), local u]
  where
    local u = case origin u of
      Checkout _ -> True
      _ -> buildStyle u == Just Local

library :: Plan -> String -> IO Unit
library plan name = fst <$> either fail pure (select plan name "lib")

main :: IO ()
main = do
  inplace <- readPlan "inplace.json"
  local <- readPlan "local.json"
  a <- library inplace "aeson"
  b <- library local "aeson"
  case origin a of
    Hackage {} | origin a == origin b -> pure ()
    _ -> fail "expected identical Hackage origins for aeson"
  unless (buildStyle a == Just Inplace && buildStyle b == Just Local &&
          localPackages inplace == expected && localPackages local == "aeson" : expected)
    (fail "expected only local aeson to violate the joint package set")
  putStrLn "PASS aeson inplace accepted, local rejected as an extra local package"

  root <- canonicalizePath "project root"
  let verify plan name = do
        u <- library plan name
        verifyOrigin u "0.1.0.0" (FromCheckout (root </> name))
  forM_ ["absolute.json", "relative.json"] $ \file -> do
    plan <- readPlanAt root file
    unless (localPackages plan == expected) (fail ("unexpected local packages in " ++ file))
    forM_ expected $ \name -> do
      observed <- verify plan name
      unless (observed == Checkout (root </> name)) (fail ("wrong checkout for " ++ name))
  let missing err = isDoesNotExistError err && ioeGetFileName err == Just (root </> "missing")
      wrong err = "canonical path" `isInfixOf` show err
  forM_ [("missing.json",missing), ("wrong.json",wrong)] $ \(file,expectedError) -> do
    plan <- readPlanAt root file
    result <- try (verify plan "hekate-client") :: IO (Either IOException Origin)
    case result of
      Left err | expectedError err -> pure ()
      _ -> fail ("unexpected verification result for " ++ file ++ ": " ++ show result)
  putStrLn "PASS relative and absolute roots agree despite cwd decoys, missing and wrong checkouts rejected"
