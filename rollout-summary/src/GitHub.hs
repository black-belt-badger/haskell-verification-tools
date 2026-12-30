{-# LANGUAGE OverloadedStrings #-}
module GitHub (collect, parseIssue, pages, response, queryGitHub) where

import Control.Monad (unless, when)
import Data.Aeson
import qualified Data.Aeson.Key
import Data.Aeson.Types (Parser, parseEither)
import Data.Char (isHexDigit)
import Data.List (nub, sort)
import Data.Maybe (catMaybes)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Report
import System.Exit (ExitCode(..))
import System.Process (readProcessWithExitCode)
import System.Timeout (timeout)

type Fetch = String -> IO Value

queryGitHub :: Fetch
queryGitHub q = do
  result <- timeout 30000000 $ readProcessWithExitCode "gh"
    ["api","--hostname","github.com","graphql","-f","query=" ++ q] ""
  case result of
    Just (ExitSuccess,out,_) | Right v <- eitherDecodeStrict' (TE.encodeUtf8 (T.pack out)) -> pure v
    _ -> fail "request failed"

response :: Value -> Parser Object
response = withObject "response" $ \o -> do
  errs <- o .:? "errors" .!= ([] :: [Value])
  unless (null errs) $ fail "partial response"
  d <- o .: "data"
  r <- d .: "repository"
  public <- r .: "visibility"
  unless (public == ("PUBLIC" :: String)) $ fail "not public"
  r .: "issue"

pages :: (Maybe String -> IO Object) -> IO [Value]
pages get = loop []
  where
    loop seen = do
      o <- get (case seen of [] -> Nothing; x:_ -> Just x)
      (xs,more,after) <- decodeWith (\p -> do
        info <- p .: "pageInfo"
        (,,) <$> p .: "nodes" <*> info .: "hasNextPage" <*> info .: "endCursor") o
      if not more then pure xs else case after of
        Just cursor | not (null cursor) && notElem cursor seen && length seen < 100 ->
          (xs ++) <$> loop (cursor:seen)
        _ -> fail "incomplete pagination"

decodeWith :: (a -> Parser b) -> a -> IO b
decodeWith parser = either (const (fail "incomplete data")) pure . parseEither parser

issueFields :: String
issueFields = "id url state stateReason repository{visibility} parent{id repository{visibility}}"

evidenceFields :: String
evidenceFields = unwords
  [ "timelineItems(last:1,itemTypes:[CLOSED_EVENT]){nodes{...on ClosedEvent{closer{"
  , "__typename ...on PullRequest{url merged repository{visibility} mergeCommit{oid url"
  , "checkSuites(first:100){pageInfo{hasNextPage} nodes{commit{oid} conclusion workflowRun{event url}}}"
  , "}}}}}}" ]

parseIssue :: Value -> Parser (Maybe Issue)
parseIssue = withObject "issue" $ \o -> do
  repo <- o .: "repository"
  visibility <- repo .: "visibility"
  if visibility /= ("PUBLIC" :: String) then pure Nothing else do
    url <- o .: "url"
    case issueParts url of Nothing -> fail "invalid issue"; Just _ -> pure ()
    st <- o .: "state"
    reason <- o .: "stateReason"
    s <- case (st :: String,reason :: Maybe String) of
      ("OPEN",_) -> pure Open
      ("CLOSED",Just "COMPLETED") -> pure Completed
      ("CLOSED",Just "NOT_PLANNED") -> pure NotPlanned
      _ -> fail "unclassified issue"
    parent <- o .: "parent"
    p <- case parent of
      Nothing -> pure Nothing
      Just entry -> do
        owner <- entry .: "repository"
        vis <- owner .: "visibility"
        if vis == ("PUBLIC" :: String) then Just <$> entry .: "id" else pure Nothing
    ev <- if s == Completed then parseEvidence o else pure Nothing
    Just <$> (Issue <$> o .: "id" <*> pure url <*> pure s <*> pure p <*> pure ev)

parseEvidence :: Object -> Parser (Maybe Evidence)
parseEvidence o = do
  timeline <- o .: "timelineItems"
  events <- timeline .: "nodes"
  case events of
    [] -> pure Nothing
    [event] -> do
      closer <- event .: "closer"
      maybe (pure Nothing) mergedPR closer
    _ -> fail "unexpected closure history"
  where
    mergedPR pr = do
      typ <- pr .: "__typename"
      if typ /= ("PullRequest" :: String) then pure Nothing else do
        repo <- pr .: "repository"
        visibility <- repo .: "visibility"
        merged <- pr .: "merged"
        if visibility /= ("PUBLIC" :: String) || not merged then pure Nothing else do
          m <- pr .: "mergeCommit"
          case m of
            Nothing -> pure Nothing
            Just commitObj -> do
              sha <- commitObj .: "oid"
              unless (length sha == 40 && all isHexDigit sha) $ fail "invalid commit"
              suites <- commitObj .: "checkSuites"
              info <- suites .: "pageInfo"
              more <- info .: "hasNextPage"
              when more $ fail "incomplete check suites"
              nodes <- suites .: "nodes"
              runs <- catMaybes <$> mapM (push sha) nodes
              Just <$> (Evidence <$> pr .: "url" <*> commitObj .: "url" <*> pure (sort (nub runs)))
    push sha suite = do
      c <- suite .: "commit"
      oid <- c .: "oid"
      run <- suite .: "workflowRun"
      case run of
        Just w | oid == (sha :: String) -> do
          event <- w .: "event"
          if event /= ("push" :: String) then pure Nothing else
            Just <$> ((,) <$> w .: "url" <*> (suite .: "conclusion" >>= pure . maybe "PENDING" id))
        _ -> pure Nothing

collect :: Fetch -> URL -> IO (Either String Report)
collect fetch url = do
  let request link fields = do
        (org,repo,n) <- maybe (fail "invalid tracker") pure (issueParts link)
        v <- fetch $ "query{repository(owner:" ++ show org ++ ",name:" ++ show repo ++
          "){visibility issue(number:" ++ n ++ "){" ++ fields ++ "}}}"
        decodeWith response v
      header = do
        o <- request url (issueFields ++ " " ++ evidenceFields ++ " body updatedAt subIssuesSummary{completed total}")
        decodeWith (\i -> do
          Just root <- parseIssue (Object i)
          counts <- i .: "subIssuesSummary"
          native <- (,) <$> counts .: "completed" <*> counts .: "total"
          stamp <- i .: "updatedAt" :: Parser String
          body <- i .: "body"
          pure (root,native,stamp,links body)) o
      connection name args fields = pages $ \cursor -> do
        let after = maybe "" (\s -> ",after:" ++ show s) cursor
        o <- request url (name ++ "(first:25" ++ args ++ after ++
          "){pageInfo{endCursor hasNextPage} nodes{" ++ fields ++ "}}")
        decodeWith (.: fromStringKey name) o
      fromStringKey = Data.Aeson.Key.fromString
  before@(root,native,_,labels) <- header
  nodes <- connection "subIssues" "" (issueFields ++ " " ++ evidenceFields)
  direct <- catMaybes <$> mapM (decodeWith parseIssue) nodes
  unless (length direct == length nodes) $ fail "incomplete direct set"
  refs <- connection "timelineItems" ",itemTypes:[CROSS_REFERENCED_EVENT]"
    "...on CrossReferencedEvent{source{__typename ...on Issue{url repository{visibility}}}}"
  backlinks <- catMaybes <$> mapM (decodeWith backlink) refs
  let known = map address (root:direct)
      extra = filter (flip notElem known) $ nub (map fst labels ++ backlinks)
  related <- catMaybes <$> mapM (\link -> do
    o <- request link (issueFields ++ " " ++ evidenceFields)
    decodeWith parseIssue (Object o)) extra
  after <- header
  unless (before == after) $ fail "changed during collection"
  pure (summarize root native labels direct related)
  where
    backlink = withObject "event" $ \o -> do
      src <- o .: "source"
      typ <- src .: "__typename"
      if typ /= ("Issue" :: String) then pure Nothing else do
        repo <- src .: "repository"
        visibility <- repo .: "visibility"
        if visibility == ("PUBLIC" :: String) then Just <$> src .: "url" else pure Nothing
