{-# LANGUAGE OverloadedStrings #-}

module Sequence (Transcript(..), Track(..), Event(..), Observation(..), readTranscript, eventJSON, sequenceView) where

import Control.Monad (foldM, unless)
import Data.Aeson (FromJSON(..), Object, Value, object, withObject, (.:), (.:?), (.=))
import qualified Data.Aeson.Key as K
import qualified Data.Aeson.KeyMap as KM
import Data.Aeson.Types (Parser, parseEither)
import qualified Data.ByteString as B
import Data.Char (isHexDigit)
import Data.List (intercalate, sortOn)
import qualified Data.Map.Strict as M
import qualified Data.Set as S
import Requirements (Reference, readReferences, referenceFields, validateReferences)
import SequenceSyntax (token)
import System.FilePath.Posix (isRelative, splitDirectories)
import System.IO (IOMode(ReadMode), withBinaryFile)
import Verification.Cabal.JSON (uniqueJSON)

data Transcript = Transcript Int String String String String String String String String [String] [Track] (Maybe String) [Reference]
data Track = Track String [Event]
data Event = Event String String Observation

data Observation
  = Request String String String   -- recipient, correlation, method
  | Reply String String            -- recipient, correlation
  | Notification String String     -- recipient, method
  | Spawn String                   -- child
  | Exit

fields :: Object -> [K.Key] -> Parser ()
fields o expected = unless (S.fromList (KM.keys o) == S.fromList expected) $
  fail ("Unexpected or missing transcript fields, expected " ++ show expected)

instance FromJSON Transcript where
  parseJSON = withObject "observed transcript" $ \o -> do
    fields (KM.delete "requirementReferences" (KM.delete "buildEvidenceSha256" o))
      ["schema","revision","run","scenario","binding","protocol","outcome","producer","sourceSha256","participants","tracks"]
    Transcript <$> o .: "schema" <*> o .: "revision" <*> o .: "run"
      <*> o .: "scenario" <*> o .: "binding" <*> o .: "protocol" <*> o .: "outcome"
      <*> o .: "producer" <*> o .: "sourceSha256" <*> o .: "participants" <*> o .: "tracks" <*> o .:? "buildEvidenceSha256"
      <*> readReferences o

instance FromJSON Track where
  parseJSON = withObject "ordered track" $ \o -> do
    fields o ["id","events"]
    Track <$> o .: "id" <*> o .: "events"

instance FromJSON Event where
  parseJSON = withObject "observed event" $ \o -> do
    ref <- o .: "ref"
    from <- o .: "from"
    kind <- o .: "kind" :: Parser String
    let parse extra constructor = fields o (["ref","from","kind"] ++ extra) >> constructor
    observation <- case kind of
      "request" -> parse ["to","correlation","method"] (Request <$> o .: "to" <*> o .: "correlation" <*> o .: "method")
      "reply" -> parse ["to","correlation"] (Reply <$> o .: "to" <*> o .: "correlation")
      "notification" -> parse ["to","method"] (Notification <$> o .: "to" <*> o .: "method")
      "spawn" -> parse ["to"] (Spawn <$> o .: "to")
      "exit" -> parse [] (pure Exit)
      _ -> fail ("Unsupported observation " ++ kind)
    pure (Event ref from observation)

ensure :: Bool -> String -> Either String ()
ensure ok message = unless ok (Left message)

unique :: Ord a => [a] -> Bool
unique items = length items == S.size (S.fromList items)

target :: Observation -> [String]
target observation = case observation of
  Request to _ _ -> [to]
  Reply to _ -> [to]
  Notification to _ -> [to]
  Spawn to -> [to]
  Exit -> []

eventRef :: Event -> String
eventRef (Event ref _ _) = ref

-- Correlation is local to a track and directed request pair. A reply
-- must match an earlier request in reverse. Keep answered keys so a
-- repeated request or reply cannot silently reassign an observation.
validateTrack :: S.Set String -> Track -> Either String [Value]
validateTrack people (Track trackId events) = do
  ensure (token trackId && not (null events)) "Each track needs a valid ID and at least one event"
  requests <- foldM step M.empty events
  pure [object ["track" .= trackId, "event" .= ref, "reason" .= ("no-reply-observed" :: String)]
        | (ref, False) <- M.elems requests]
  where
    step pending (Event ref from observation) = do
      let to = target observation
      ensure (token ref && all (`S.member` people) (from : to) && from `notElem` to)
        ("Invalid event reference or participant at " ++ ref)
      case observation of
        Request peer ident method -> do
          let key = (from,peer,ident)
          ensure (token ident && token method && M.notMember key pending)
            ("Invalid or repeated request correlation at " ++ ref)
          pure (M.insert key (ref, False) pending)
        Reply peer ident -> do
          let key = (peer,from,ident)
          case M.lookup key pending of
            Just (request, False) -> pure (M.insert key (request, True) pending)
            _ -> Left ("Reply has no outstanding request at " ++ ref)
        Notification _ method -> ensure (token method) ("Invalid notification method at " ++ ref) >> pure pending
        _ -> pure pending

sequenceView :: FilePath -> String -> String -> IO (Value, Maybe String)
sequenceView file expectedRevision expectedRun = do
  (transcript, gaps) <- readTranscript file expectedRevision expectedRun
  pure (project transcript gaps)

readTranscript :: FilePath -> String -> String -> IO (Transcript, [Value])
readTranscript file expectedRevision expectedRun = do
  bytes <- withBinaryFile file ReadMode $ \handle -> B.hGet handle (2 * 1024 * 1024 + 1)
  unless (B.length bytes <= 2 * 1024 * 1024) (fail "Transcript exceeds 2 MiB")
  transcript <- either fail pure (uniqueJSON bytes >>= parseEither parseJSON)
  gaps <- either fail pure (validateTranscript expectedRevision expectedRun transcript)
  pure (transcript, gaps)

validateTranscript :: String -> String -> Transcript -> Either String [Value]
validateTranscript expectedRevision expectedRun (Transcript schema revision run scenario binding protocol outcome producer sourceDigest people tracks buildDigest refs) = do
  ensure (hex 40 revision && expectedRevision == revision && expectedRun == run) "Transcript revision or run does not match the requested capture"
  ensure (schema == 1 && hex 64 sourceDigest && maybe True (hex 64) buildDigest && not (null producer) && isRelative producer &&
          all (\part -> token part && part `notElem` [".",".."]) (splitDirectories producer) &&
          all token [run,scenario,binding,protocol]) "Invalid transcript metadata"
  ensure (unique people && all token people) "Invalid or repeated participant"
  ensure (outcome `elem` ["passed","skipped"]) "Transcript requires a passing or skipped test result"
  let observers = S.fromList people
      allEvents = concat [events | Track _ events <- tracks]
  ensure (unique [name | Track name _ <- tracks] && unique (map eventRef allEvents)) "Repeated track ID or observation reference"
  ensure (outcome == "passed" || null allEvents) "Skipped test supplied stale observations"
  validateReferences (S.fromList [ref | Event ref _ observation <- allEvents, interaction observation]) refs
  concat <$> traverse (validateTrack observers) (sortOn (\(Track name _) -> name) tracks)
  where hex n text = length text == n && all isHexDigit text
        interaction (Spawn _) = False
        interaction Exit = False
        interaction _ = True

project :: Transcript -> [Value] -> (Value, Maybe String)
project (Transcript _ revision run scenario binding protocol outcome producer sourceDigest _ tracks _ refs) gaps =
  let sorted = sortOn (\(Track name _) -> name) tracks
      allEvents = concat [events | Track _ events <- sorted]
      observed = S.toAscList (S.fromList (concat [from : target observation | Event _ from observation <- allEvents]))
      aliases = M.fromAscList (zip observed ["p" ++ show n | n <- [1 :: Int ..]])
      alias person = aliases M.! person
      emptyReason = if outcome == "skipped" then "test-skipped" else "no-observations" :: String
      evidence = object (
        [ "schema" .= (1 :: Int), "kind" .= ("observed-sequence" :: String)
        , "checkoutRevision" .= revision, "run" .= run, "scenario" .= scenario
        , "binding" .= binding, "protocol" .= protocol, "outcome" .= outcome
        , "producer" .= producer, "sourceSha256" .= sourceDigest
        , "participants" .= [object ["id" .= person, "alias" .= alias person] | person <- observed]
        , "tracks" .= [object ["id" .= name, "events" .= map eventJSON events] | Track name events <- sorted]
        , "omissions" .= if null allEvents then [object ["reason" .= emptyReason]] else gaps ] ++ referenceFields refs)
      diagram = unlines (["@startuml", intercalate " / " ["title " ++ scenario,binding,protocol]] ++
                map (\person -> "participant \"" ++ person ++ "\" as " ++ alias person) observed ++
                renderTracks alias sorted ++ ["@enduml"])
  in (evidence, if null allEvents then Nothing else Just diagram)

eventJSON :: Event -> Value
eventJSON (Event ref from observation) = object (["ref" .= ref, "from" .= from] ++ case observation of
  Request to ident method -> ["kind" .= ("request" :: String), "to" .= to, "correlation" .= ident, "method" .= method]
  Reply to ident -> ["kind" .= ("reply" :: String), "to" .= to, "correlation" .= ident]
  Notification to method -> ["kind" .= ("notification" :: String), "to" .= to, "method" .= method]
  Spawn to -> ["kind" .= ("spawn" :: String), "to" .= to]
  Exit -> ["kind" .= ("exit" :: String)])

renderTracks :: (String -> String) -> [Track] -> [String]
renderTracks alias tracks = case tracks of
  [] -> []
  [Track _ events] -> map event events
  Track label events:others ->
    ["par " ++ label] ++ map event events ++
    concat [["else " ++ name] ++ map event observations | Track name observations <- others] ++ ["end"]
  where
    event (Event _ from observation) = case observation of
      Request to ident method -> arrow "->" to ("request " ++ method ++ " #" ++ ident)
      Reply to ident -> arrow "-->" to ("reply #" ++ ident)
      Notification to method -> arrow "->" to ("notification " ++ method)
      Spawn to -> arrow "->" to "spawn"
      Exit -> "note over " ++ alias from ++ " : exit"
      where arrow direction to payload = unwords [alias from,direction,alias to,":",payload]
