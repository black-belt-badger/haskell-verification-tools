module Main (main) where

import Control.Monad (forM_, unless)
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as C
import Data.Char (toUpper)
import Data.List (permutations)
import Verification.Archive.Inventory

assertEqual :: (Eq a, Show a) => String -> a -> a -> IO ()
assertEqual label expected actual = unless (expected == actual) $
  fail (label ++ ": expected " ++ show expected ++ ", got " ++ show actual)

main :: IO ()
main = do
  let abc = C.pack "abc"
      digest = sha256 abc
      other = sha256 B.empty
      vector = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
      empty = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
  assertEqual "abc vector" vector (show digest)
  assertEqual "empty vector" empty (show other)
  forM_ [vector, map toUpper vector] $ \hex ->
    assertEqual "hex" (Just digest) (parseSHA256 hex)
  forM_ ["", take 63 vector, vector ++ "0", vector ++ "\n", 'g' : drop 1 vector,
         replicate 64 '\xff10', ' ' : drop 1 vector] $ \invalid ->
    assertEqual "malformed digest" Nothing (parseSHA256 invalid)
  assertEqual "matching ledger" [] (checkDigest "pkg.gz" digest abc)
  let altered = B.snoc abc 0
  assertEqual "NUL changes digest" [Problem "pkg.gz" (DigestMismatch digest (sha256 altered))]
    (checkDigest "pkg.gz" digest altered)

  let p = "pkg/app/run"
      want = Expected p digest (Just True)
      file = Regular p digest True
      check label es ms problems = assertEqual label problems (compareInventory es ms)
  check "optional directory headers" [want] [file] []
  check "mixed ancestors" [want] [Directory "pkg/", file, Directory "pkg/app"] []
  check "empty policy" [] [] [Problem "" EmptyInventory]
  check "empty policy with file" [] [file] [Problem "" EmptyInventory, Problem p Unlisted]
  check "empty archive" [want] [] [Problem p Missing]
  check "empty file" [Expected p other Nothing] [Regular p other False] []
  check "same bytes at wrong prefix" [want] [Regular "other/run" digest True]
    [Problem "other/run" Unlisted, Problem p Missing]
  check "extra directory" [want] [file, Directory "pkg/empty/"] [Problem "pkg/empty" Unlisted]
  check "wrong type" [want] [Directory p] [Problem p UnexpectedType]
  check "unsupported" [want] [Unsupported p] [Problem p UnexpectedType]
  check "link as ancestor" [want] [file, Unsupported "pkg"] [Problem "pkg" UnexpectedType]
  check "regular as ancestor" [want] [file, Regular "pkg" other False] [Problem "pkg" Unlisted]
  check "impossible inventory" [want, Expected "pkg" other Nothing] [file, Regular "pkg" other False]
    [Problem "pkg" FileIsParent]
  check "repeated expected" [want, want] [file] [Problem p (RepeatedExpected 2)]
  check "repeated file" [want] [file, file] [Problem p (RepeatedMember 2)]
  check "file/directory collision" [want] [file, Directory (p ++ "/")] [Problem p (RepeatedMember 2)]
  check "directory aliases" [want] [Directory "pkg", Directory "pkg/", file]
    [Problem "pkg" (RepeatedMember 2)]
  check "ignored mode" [Expected p digest Nothing] [Regular p digest False] []
  check "unexpected executable" [Expected p digest (Just False)] [file]
    [Problem p (ExecutableMismatch False True)]
  check "combined changes" [want] [Regular p other False]
    [Problem p (DigestMismatch digest other), Problem p (ExecutableMismatch True False)]

  forM_ ["", ".", "..", "/abs", "//host", "x//y", "./x", "x/.", "x/../y", "x/..",
         "x/", "C:/a", "C:x", "a\\b", "x\0y", "x\ny", "x\DEL", "\xd800"] $ \bad -> do
    assertEqual ("unsafe " ++ show bad) False (validPath bad)
    check "matching unsafe names" [Expected bad digest Nothing] [Regular bad digest False]
      [Problem bad UnsafeExpectedPath, Problem bad UnsafeMemberPath]
  check "double directory slash" [want] [file, Directory "pkg//"]
    [Problem "pkg/" UnsafeMemberPath, Problem "pkg/" Unlisted]
  forM_ ["x", ".hidden", "a/b c", "pkg/Łódź", "pkg/..."] $ \good ->
    assertEqual "valid path" True (validPath good)

  let es = [want, Expected "a" other Nothing]
      ms = [file, Regular p other False, Directory "pkg", Unsupported "z", Regular "Ł" other True]
      expected = [Problem "a" Missing, Problem p (RepeatedMember 2),
                  Problem "z" UnexpectedType, Problem "Ł" Unlisted]
      golden = C.pack "\"a\" Missing\n\"pkg/app/run\" RepeatedMember 2\n\"z\" UnexpectedType\n\"\\321\" Unlisted\n"
  forM_ (permutations es) $ \order ->
    forM_ (permutations ms) $ \headers ->
      check "order independent" order headers expected
  assertEqual "sorted ASCII report" golden (renderReport (reverse expected))
  assertEqual "success" B.empty (renderReport [])
  B.putStr (renderReport expected)
  putStrLn "PASS digests, paths, types, modes, multiplicity and 240 permutations"
