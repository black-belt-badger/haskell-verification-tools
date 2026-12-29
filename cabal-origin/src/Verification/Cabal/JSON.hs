-- Aeson normally collapses repeated keys. Check the decoded keys (including
-- escapes) before constructing a Value, even in nested component maps.
module Verification.Cabal.JSON (uniqueJSON) where

import Data.Aeson (Value, eitherDecodeStrict)
import Data.Aeson.Decoding.ByteString (bsToTokens)
import Data.Aeson.Decoding.Tokens
import qualified Data.ByteString as B
import qualified Data.Set as S

uniqueJSON :: B.ByteString -> Either String Value
uniqueJSON bytes = do
  _ <- walk (bsToTokens bytes)
  eitherDecodeStrict bytes
  where
    walk :: Tokens k String -> Either String k
    walk (TkLit _ k) = Right k
    walk (TkNumber _ k) = Right k
    walk (TkText _ k) = Right k
    walk (TkErr e) = Left e
    walk (TkArrayOpen a) = array a
    walk (TkRecordOpen o) = object S.empty o

    array (TkArrayEnd k) = Right k
    array (TkArrayErr e) = Left e
    array (TkItem item) = walk item >>= array

    object _ (TkRecordEnd k) = Right k
    object _ (TkRecordErr e) = Left e
    object seen (TkPair key item)
      | S.member key seen = Left ("duplicate JSON key " ++ show key)
      | otherwise = walk item >>= object (S.insert key seen)
