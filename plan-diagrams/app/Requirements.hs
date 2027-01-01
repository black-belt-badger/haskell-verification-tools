{-# LANGUAGE OverloadedStrings #-}

module Requirements
  ( Reference, referenceEvent, requirementRepository, readReferences, referenceFields, referenceLinks
  , validateReferences, validateObservedReferences, identifier, segment, validRepository
  ) where

import Control.Monad (unless)
import Data.Aeson (FromJSON(..), Object, ToJSON(..), Value, object, withObject, (.:), (.:?), (.!=), (.=))
import qualified Data.Aeson.KeyMap as KM
import Data.Aeson.Types (Pair, Parser, parseEither)
import Data.Char (isAscii, isAlphaNum, isHexDigit, toLower)
import qualified Data.Set as S
import SequenceSyntax (token)
import System.FilePath (joinPath, splitDirectories)

data Reference = Reference String Source deriving (Eq, Ord)
data Source = Source String String String FilePath Int deriving (Eq, Ord)

referenceEvent :: Reference -> String
referenceEvent (Reference event _) = event

requirementRepository :: Reference -> String
requirementRepository (Reference _ (Source _ repo _ _ _)) = repo

instance FromJSON Reference where
  parseJSON = withObject "requirement reference" $ \o -> do
    unless (KM.size o == 2) (fail "Expected an event and requirement source")
    event <- o .: "event"
    unless (length event <= 160 && token event) (fail "Invalid requirement event reference")
    Reference event <$> o .: "requirement"

instance FromJSON Source where
  parseJSON = withObject "pinned requirement source" $ \o -> do
    unless (KM.size o == 5) (fail "Expected a requirement ID, repository, revision, path and line")
    ident <- o .: "id"
    repo <- o .: "repository"
    revision <- o .: "revision"
    path <- o .: "path"
    line <- o .: "line"
    let segments = splitDirectories path
    unless (segment ident && validRepository repo && length revision == 40 && all isHexDigit revision &&
            not (null segments) && length path <= 512 && all segment segments &&
            path == joinPath segments && line > 0)
      (fail "Invalid pinned requirement source")
    pure (Source ident repo (map toLower revision) path line)

instance ToJSON Reference where
  toJSON (Reference event source) = object ["event" .= event, "requirement" .= source]

instance ToJSON Source where
  toJSON (Source ident repo revision path line) =
    object ["id" .= ident, "repository" .= repo, "revision" .= revision, "path" .= path, "line" .= line]

readReferences :: Object -> Parser [Reference]
readReferences o = do
  refs <- o .:? "requirementReferences" .!= []
  let ordered = S.fromList refs
  unless (length refs <= 64 && S.size ordered == length refs) (fail "Duplicate or oversized requirement references")
  pure (S.toAscList ordered)

referenceFields :: [Reference] -> [Pair]
referenceFields refs = ["requirementReferences" .= refs | not (null refs)]

referenceLinks :: [Reference] -> [(String, String)]
referenceLinks refs = S.toAscList (S.fromList
  [(ident, "https://github.com/" ++ repo ++ "/blob/" ++ revision ++ "/" ++ path ++ "#L" ++ show line) |
   Reference _ (Source ident repo revision path line) <- refs])

validateReferences :: S.Set String -> [Reference] -> Either String ()
validateReferences events refs =
  unless (all ((`S.member` events) . referenceEvent) refs) (Left "Requirement reference has no matching interaction event")

validateObservedReferences :: [Value] -> [Reference] -> Either String ()
validateObservedReferences _ [] = pure ()
validateObservedReferences rows refs = do
  events <- traverse (parseEither (withObject "dynamic relationship" $ \row ->
    row .: "observedIn" >>= withObject "observation" (\observation ->
    observation .: "event" >>= withObject "event" (.: "ref")))) rows
  validateReferences (S.fromList events) refs

identifier :: String -> Bool
identifier text = not (null text) && length text <= 160 &&
  all (\c -> isAscii c && (isAlphaNum c || elem c ("-_.+" :: String))) text

segment :: String -> Bool
segment text = identifier text && text /= "." && text /= ".."

validRepository :: String -> Bool
validRepository namespace = case splitDirectories namespace of
  [owner, repo] -> all segment [owner,repo] && namespace == owner ++ "/" ++ repo
  _ -> False
