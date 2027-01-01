module Main (main) where

import Control.Monad (unless)
import System.Environment (getArgs)
import Verification.Diagrams.Wiring (Wiring, component, connect, runWiringCaptured)

data Request = Request Int
data Decision = Decision Int

parseRequest :: Wiring String Request
parseRequest = component "RequestDecoder" (pure . Request . length)

applyPolicy :: Wiring Request Request
applyPolicy = component "BuyerPolicy" (\(Request requested) -> pure (Request (requested + 2)))

decide :: Wiring Request Decision
decide = component "SellerDecision" (\(Request requested) -> pure (Decision (requested * 3)))

main :: IO ()
main = do
  args <- getArgs
  case args of
    ["wired", revision, path] ->
      check path revision (connect parseRequest (connect applyPolicy decide)) 90
    ["reduced", revision, path] ->
      check path revision (connect parseRequest decide) 84
    _ -> fail "Expected wired or reduced, a revision and a capture path"
  where
    check path revision wiring expected = do
      Decision actual <- runWiringCaptured path revision "contract" wiring "HEKATE_COMPONENT_PRIVATE_RAW"
      unless (actual == expected) (fail "Unexpected decision from the assembled pipeline")
