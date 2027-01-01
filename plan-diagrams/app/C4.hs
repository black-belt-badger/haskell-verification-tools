{-# LANGUAGE OverloadedStrings #-}

module C4 (C4View(..), c4Source, c4View, c4Input, c4Include,
           quoted, macro, relationship, composeIdentifier, contextIdentifier, imageReference, composeConditions,
           kubernetesPodTypes, terraformIdentifier, terraformAddress, terraformActions) where

import Control.Monad (guard, unless)
import Data.Aeson (Value, object, (.=))
import Data.Aeson.Types (Pair)
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as C
import Data.Char (isAlpha, isAscii, isAlphaNum, isDigit, isHexDigit)
import Data.List (intercalate, isPrefixOf, sortOn, stripPrefix)
import qualified Data.Map.Strict as M
import qualified Data.Set as S
import Requirements (referenceEvent, referenceFields)
import Sequence (Transcript(..), Track(..), Event(..), Observation(..), eventJSON, readTranscript)
import SequenceSyntax (token)
import System.IO.Error (catchIOError)
import Verification.Diagrams.Wiring (wiringLabel)

data C4View = Containers | Dynamic String

c4Source :: C4View -> String
c4Source Containers = "c4-containers"
c4Source (Dynamic _) = "c4-dynamic"

c4Include :: String -> String
c4Include "c4-dynamic" = "!include <C4/C4_Dynamic>"
c4Include "c4-components" = "!include <C4/C4_Component>"
c4Include "c4-context" = "!include <C4/C4_Context>"
c4Include "c4-compose" = "!include <C4/C4_Deployment>"
c4Include "c4-kubernetes" = "!include <C4/C4_Deployment>"
c4Include "c4-terraform" = "!include <C4/C4_Deployment>"
c4Include "c4-image-joins" = "!include <C4/C4_Deployment>"
c4Include _ = "!include <C4/C4_Container>"

data Message = Message String Event String String String
-- Track, original event, sender, recipient and display label.

c4View :: C4View -> String -> Maybe (FilePath, String) -> IO (Value, Maybe String)
c4View mode revision source = case source of
  Nothing -> pure (evidence [] [] [] [omission "no-runtime-evidence"], Nothing)
  Just (file, run) -> do
    (Transcript _ _ _ scenario binding protocol outcome producer fingerprint _ recorded buildDigest refs, _) <-
      readTranscript file revision run `catchIOError` \_ -> fail "Missing, invalid or stale C4 transcript"
    let tracks = sortOn (\(Track label _) -> label) recorded
        selected = case mode of
          Containers -> tracks
          Dynamic track -> filter (\(Track name _) -> name == track) tracks
    case mode of
      Dynamic track -> do
        unless (token track) (fail "Invalid C4 track selector")
        unless (null tracks || not (null selected)) (fail "Requested C4 track is absent")
      Containers -> pure ()
    let processMap = M.fromListWith (flip (++))
          [(person, [object ["track" .= track, "event" .= eventJSON event]]) |
            Track track events <- tracks, event@(Event _ from item) <- events,
            person <- case item of { Spawn child -> [child]; Exit -> [from]; _ -> [] }]
        candidates = [message | Track track events <- selected, event <- events, Just message <- [toMessage track event]]
        known (Message _ _ from to _) = M.member from processMap && M.member to processMap
        accepted = filter known candidates
        visibleRefs = S.fromList [ref | Message _ (Event ref _ _) _ _ _ <- accepted]
        omitted = [object ["reason" .= ("unconfirmed-process" :: String), "track" .= track, "event" .= ref] |
                    message@(Message track (Event ref _ _) _ _ _) <- candidates, not (known message)]
        participants = case mode of
          Containers -> M.keys processMap
          Dynamic _ -> S.toAscList (S.fromList (concat [[from,to] | Message _ _ from to _ <- accepted]))
        aliases = M.fromList (zip participants ["c" ++ show n | n <- [1 :: Int ..]])
        alias person = aliases M.! person
        processes = [object ["id" .= person, "alias" .= alias person, "observedIn" .= (processMap M.! person)] |
                       person <- participants]
        relations = case mode of
          Containers -> [edge from to observations |
            ((from,to), observations) <- M.toAscList (M.fromListWith (flip (++))
              [((from,to), [observed message]) | message@(Message _ _ from to _) <- accepted])]
          Dynamic _ -> [object ["step" .= step, "from" .= from, "to" .= to, "observedIn" .= observed message] |
            (step,message@(Message _ _ from to _)) <- numbered accepted]
        edge from to observations = object ["from" .= from, "to" .= to, "observedIn" .= observations]
        emptyReason
          | outcome == "skipped" = "test-skipped"
          | M.null processMap = "no-observed-processes"
          | otherwise = "no-observed-interactions"
        capture = ["run" .= run, "scenario" .= scenario, "binding" .= binding, "protocol" .= protocol,
                   "outcome" .= outcome, "producer" .= producer, "sourceSha256" .= fingerprint] ++
                  ["buildEvidenceSha256" .= digest | Just digest <- [buildDigest]] ++
                  referenceFields (filter (( `S.member` visibleRefs) . referenceEvent) refs)
        missing = [omission emptyReason | null participants] ++ omitted
        suffix = case mode of { Containers -> "containers"; Dynamic track -> track }
        statements = case mode of
          Containers -> [relationship (alias from) (alias to) "Observed protocol traffic" binding |
            (from,to) <- S.toAscList (S.fromList [(a,b) | Message _ _ a b _ <- accepted])]
          Dynamic _ -> [relationship (alias from) (alias to) (show step ++ ". " ++ label) binding |
            (step,Message _ _ from to label) <- numbered accepted]
        diagram = unlines (["@startuml", c4Include (c4Source mode), "title " ++ scenario ++ " / " ++ suffix] ++
                   map (\person -> macro "Container" [alias person, quoted person, quoted "Observed test process"]) participants ++
                   statements ++ ["@enduml"])
    pure (evidence capture processes relations missing, if null participants then Nothing else Just diagram)
  where
    evidence :: [Pair] -> [Value] -> [Value] -> [Value] -> Value
    evidence capture nodes edges omissions = object
      (["schema" .= (1 :: Int), "kind" .= c4Source mode, "scope" .= ("test-run" :: String),
        "checkoutRevision" .= revision, "containers" .= nodes, "relationships" .= edges, "omissions" .= omissions] ++
       ["track" .= name | Dynamic name <- [mode]] ++ capture)
    omission reason = object ["reason" .= (reason :: String)]
    numbered = zip [1 :: Int ..]
    observed (Message track event _ _ _) = object ["track" .= track, "event" .= eventJSON event]

toMessage :: String -> Event -> Maybe Message
toMessage track event@(Event _ from item) = case item of
  Request to _ method -> Just (message to ("request " ++ method))
  Reply to _ -> Just (message to "reply")
  Notification to method -> Just (message to ("notification " ++ method))
  _ -> Nothing
  where message = Message track event from

quoted :: String -> String
quoted label = "\"" ++ label ++ "\""

macro :: String -> [String] -> String
macro name args = name ++ "(" ++ intercalate ", " args ++ ")"

relationship :: String -> String -> String -> String -> String
relationship from to label binding = macro "Rel" [from,to,quoted label,quoted binding]

composeConditions :: [String]
composeConditions = ["service_started","service_healthy","service_completed_successfully"]

composeIdentifier :: String -> Bool
composeIdentifier value = not (null value) &&
  all (\c -> isAscii c && (isAlphaNum c || elem c ("-._" :: String))) value

contextIdentifier :: String -> Bool
contextIdentifier value = length value <= 128 && token value && composeIdentifier value

imageReference :: String -> Bool
imageReference ref = length ref <= 512 && case break (== '@') ref of
  (tag, []) -> validName tag
  (tag, '@':suffix) | Just hash <- stripPrefix "sha256:" suffix ->
    validName tag && length hash == 64 && all isHexDigit hash
  _ -> False
  where
    validName (first:rest) = asciiName first && all (\c -> asciiName c || elem c ("._/:-" :: String)) rest
    validName [] = False
    asciiName c = isAscii c && isAlphaNum c

kubernetesPodTypes :: [String]
kubernetesPodTypes = "Kubernetes Pod" : map (++ " pod template")
  ["Deployment","StatefulSet","DaemonSet","ReplicaSet","Job","CronJob"]

terraformIdentifier :: String -> Bool
terraformIdentifier [] = False
terraformIdentifier name@(first:rest) = length name <= 128 &&
  isAscii first && (isAlpha first || first == '_') &&
  all (\c -> isAscii c && (isAlphaNum c || elem c ("_-" :: String))) rest

terraformAddress :: String -> Bool
terraformAddress value = case break (== '.') value of
  (kind,'.':name) -> terraformIdentifier kind && terraformIdentifier name
  _ -> False

terraformActions :: [String]
terraformActions = ["create","update","no-op","replace"]

-- Only the exact bundled C4 include and generated macro calls pass.
-- Source text cannot choose a style, a URL, a sprite, or another include.
c4Input :: String -> B.ByteString -> Maybe B.ByteString
c4Input kind bytes = case lines (C.unpack bytes) of
  "@startuml":library:title:rest | library == c4Include kind, "@enduml":body <- reverse rest -> do
    case words title of
      ["title",scenario,"/",scope] -> guard (all token [scenario,scope] && title == unwords (words title))
      _ -> Nothing
    (before,nodes,after,edges) <- if kind == "c4-components" then componentBody title (reverse body)
      else let (elements,relations) = span (not . ("Rel(" `isPrefixOf`)) (reverse body)
           in pure ([],elements,[],relations)
    let nodeMacro :: String
        nodeMacro
          | kind == "c4-context" = "System"
          | kind == "c4-components" = "Component"
          | elem kind ["c4-compose","c4-kubernetes","c4-terraform","c4-image-joins"] = "Deployment_Node"
          | otherwise = "Container"
    ids <- traverse (node nodeMacro) nodes
    let aliases = S.fromList ids
    guard (not (null ids) && S.size aliases == length ids)
    guard (kind /= "c4-context" || (take 1 ids == ["c1"] && length ids > 1 &&
      map (arguments "Rel") edges ==
        [Just ["c1",ident,quoted "Declares external link",quoted "Compose configuration"] | ident <- drop 1 ids]))
    guard (kind /= "c4-components" || (length ids <= 32 && map (arguments "Rel") edges ==
      [Just [from,to,quoted "Passes result to",quoted "In-process wiring"] | (from,to) <- zip ids (drop 1 ids)]))
    guard (and (zipWith (edge aliases) [1 :: Int ..] edges))
    pure (C.pack (unlines (["@startuml",library,"!pragma layout smetana","skinparam defaultFontName DejaVu Sans",title] ++
                          before ++ nodes ++ after ++ edges ++ ["@enduml"])))
  _ -> Nothing
  where
    componentBody title (boundary:body) = do
      statement <- stripSuffix " {" boundary
      ["app",label] <- arguments "Container_Boundary" statement
      ["title",executable,"/",run] <- pure (words title)
      guard (label == quoted executable && all wiringLabel [executable,run])
      let (nodes,rest) = break (== "}") body
      "}":edges <- pure rest
      pure ([boundary],nodes,["}"],edges)
    componentBody _ [] = Nothing
    stripSuffix suffix text = reverse <$> stripPrefix (reverse suffix) (reverse text)
    node "Component" line = case arguments "Component" line of
      Just [ident,label,"\"Haskell\""] | validAlias ident, Just name <- unquote label, wiringLabel name -> Just ident
      _ -> Nothing
    node "System" line = case (arguments "System" line, arguments "System_Ext" line) of
      (Just ["c1",label,"\"Compose project\""],_) | contextLabel label -> Just "c1"
      (_,Just [ident,label,"\"External Compose link target\""])
        | ident /= "c1" && validAlias ident && contextLabel label -> Just ident
      _ -> Nothing
    node "Deployment_Node" line = case arguments "Deployment_Node" line of
      Just [ident,label,"\"Terraform resource\"",description]
        | kind == "c4-terraform", validAlias ident
        , Just address <- unquote label, terraformAddress address
        , Just words' <- words <$> unquote description
        , [action,"/","unknown","fields",count] <- words'
        , elem action terraformActions
        , count == "all" || (not (null count) && all isDigit count) -> Just ident
      Just [ident,label,resource]
        | kind == "c4-kubernetes", validAlias ident, quotedToken label
        , elem resource (map quoted ("Kubernetes Service" : kubernetesPodTypes)) -> Just ident
      Just [ident,label,resource]
        | kind == "c4-image-joins", validAlias ident, quotedToken label
        , elem resource (map quoted ["Kubernetes container","Built OCI image"]) -> Just ident
      Just [ident,label,"\"Compose service\""]
        | kind == "c4-compose", validAlias ident, composeLabel label -> Just ident
      Just [ident,label,"\"Compose service\"",description]
        | kind == "c4-compose", validAlias ident, composeLabel label
        , Just image <- unquote description >>= stripPrefix "Image "
        , imageReference image -> Just ident
      _ -> Nothing
    node _ line = case arguments "Container" line of
      Just [ident,label,"\"Observed test process\""] | validAlias ident && quotedToken label -> Just ident
      _ -> Nothing
    validAlias ('c':first:rest) = first >= '1' && first <= '9' && all isDigit rest
    validAlias _ = False
    edge aliases n line = case arguments "Rel" line of
      Just [from,to,label,binding] -> from /= to && all (\name -> S.member name aliases) [from,to] &&
        case kind of
          "c4-context" -> from == "c1" && label == quoted "Declares external link" &&
            binding == quoted "Compose configuration"
          "c4-components" -> label == quoted "Passes result to" && binding == quoted "In-process wiring"
          "c4-compose" -> elem binding (map quoted ["Required","Optional"]) &&
            elem label (map (quoted . ("Startup " ++)) composeConditions)
          "c4-kubernetes" -> label == quoted "Selects pod labels" && binding == quoted "Declared routing"
          "c4-terraform" -> elem label (map quoted ["Configuration reference","Provisioning dependency"]) &&
            binding == quoted "Terraform plan"
          "c4-image-joins" -> label == quoted "Image digest matches" && binding == quoted "Declared build binding"
          "c4-dynamic" -> quotedToken binding && dynamic n label
          _ -> quotedToken binding && label == quoted "Observed protocol traffic"
      _ -> False
    dynamic n label = case unquote label >>= stripPrefix (show n ++ ". ") of
      Just "reply" -> True
      Just payload -> case words payload of
        [verb,method] -> elem verb ["request","notification"] && token method && payload == unwords [verb,method]
        _ -> False
      _ -> False
    quotedToken = maybe False token . unquote
    contextLabel = maybe False contextIdentifier . unquote
    composeLabel = maybe False composeIdentifier . unquote
    unquote ('"':rest) | '"':value <- reverse rest = Just (reverse value)
    unquote _ = Nothing
    arguments name line = do
      args <- stripPrefix (name ++ "(") line
      ')':body <- pure (reverse args)
      parts <- commaSeparated (reverse body)
      guard (macro name parts == line)
      pure parts
    commaSeparated line = case break (== ',') line of
      (part, []) -> Just [part]
      (part, ',':' ':rest) -> (part :) <$> commaSeparated rest
      _ -> Nothing
