{-# LANGUAGE OverloadedStrings #-}

module Verification.Diagrams.Wiring
  ( Wiring, component, connect, runWiring, runWiringCaptured, wiringLabel
  ) where

import Control.Monad (unless)
import Data.Aeson (Value, encode, object, (.=))
import qualified Data.ByteString.Lazy as L
import Data.Char (isAscii, isAlphaNum, isHexDigit)
import Data.List (nub)
import GHC.Stack (HasCallStack, callStack, getCallStack, srcLocModule, srcLocStartCol, srcLocStartLine)
import System.Environment (getProgName)

data Site = Site String Int Int
data Entry = Entry String Site
data Link = Link String String Site

-- The same composition supplies the action and its evidence. The
-- constructors are private so callers cannot attach an independent graph.
data Wiring a b = Wiring (a -> IO b) Entry Entry [Entry] [Link]

component :: HasCallStack => String -> (a -> IO b) -> Wiring a b
component name action = Wiring action entry entry [entry] []
  where entry = Entry name site

connect :: HasCallStack => Wiring a b -> Wiring b c -> Wiring a c
connect (Wiring before first (Entry from _) left incoming) (Wiring after (Entry to _) lastEntry right outgoing) =
  Wiring (\input -> before input >>= after) first lastEntry (left ++ right) (incoming ++ Link from to site : outgoing)

runWiring :: Wiring a b -> a -> IO b
runWiring (Wiring action _ _ _ _) = action

runWiringCaptured :: FilePath -> String -> String -> Wiring a b -> a -> IO b
runWiringCaptured destination revision run wiring@(Wiring _ _ _ entries links) input = do
  executable <- getProgName
  let names = [name | Entry name _ <- entries]
  unless (length revision == 40 && all isHexDigit revision &&
          length names <= 32 && length (nub names) == length names &&
          all wiringLabel (run:executable:names) &&
          all (\(Entry _ location) -> validSite location) entries &&
          all (\(Link _ _ location) -> validSite location) links)
    (fail "Invalid or oversized component wiring metadata")
  result <- runWiring wiring input
  L.writeFile destination (encode (object
    ["schema" .= (1 :: Int), "revision" .= revision, "run" .= run, "executable" .= executable,
     "components" .= [object ["name" .= name, "site" .= siteValue location] | Entry name location <- entries],
     "links" .= [object ["from" .= from, "to" .= to, "site" .= siteValue location] |
                  Link from to location <- links]]) <> "\n")
  pure result

wiringLabel :: String -> Bool
wiringLabel [] = False
wiringLabel name@(first:_) = isAscii first && isAlphaNum first && length name <= 128 &&
  all (\c -> isAscii c && (isAlphaNum c || elem c ("-._" :: String))) name

site :: HasCallStack => Site
site = case drop 1 (getCallStack callStack) of
  (_, location):_ -> Site (srcLocModule location) (srcLocStartLine location) (srcLocStartCol location)
  [] -> Site "" 0 0

validSite :: Site -> Bool
validSite (Site name line column) = wiringLabel name && line > 0 && column > 0

siteValue :: Site -> Value
siteValue (Site name line column) = object ["module" .= name, "line" .= line, "column" .= column]
