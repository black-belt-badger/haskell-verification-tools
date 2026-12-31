{-# LANGUAGE OverloadedStrings #-}

module PublishedDocs (checkPublished) where

import Control.Exception (catch)
import Control.Monad (unless, when)
import Data.Aeson (FromJSON(..), eitherDecodeStrict', withObject, (.:), (.:?), (.!=))
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as C
import Data.Char (isAscii, isAlphaNum, isAlpha, toLower)
import Data.IORef (newIORef, readIORef, modifyIORef')
import Data.List (find, intercalate)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import qualified Data.Text as T
import qualified Data.Text.Encoding as UTF8
import DocLinks (percentDecode)
import qualified Network.HTTP.Client as HTTP
import Network.HTTP.Client.TLS (tlsManagerSettings)
import Network.HTTP.Types.Status (statusCode)
import Network.URI (URI(..), URIAuth(..), parseURI, parseURIReference, relativeTo)
import System.IO (IOMode(ReadMode), withBinaryFile)
import System.IO.Error (ioeGetErrorString, tryIOError)
import System.Timeout (timeout)
import Text.HTML.TagSoup (Tag(..), canonicalizeTags, parseTags)

data Policy = Policy String String [String] [Target]
data Target = Target String String (Maybe String)
data Reply = Reply Int String (Maybe String) B.ByteString

instance FromJSON Policy where
  parseJSON = withObject "publication policy" $ \o ->
    Policy <$> o .: "entry" <*> o .: "entryFinal" <*> o .: "allowed" <*> o .: "links"

instance FromJSON Target where
  parseJSON = withObject "published link" $ \o ->
    Target <$> o .: "href" <*> o .: "final" <*> o .:? "anchorId"

instance FromJSON Reply where
  parseJSON = withObject "published response" $ \o ->
    Reply <$> o .: "status" <*> o .:? "contentType" .!= "" <*> o .:? "location"
          <*> (UTF8.encodeUtf8 <$> o .:? "body" .!= "")

type Fetch = URI -> IO Reply

maxBody :: Int
maxBody = 2 * 1024 * 1024

ensure :: Bool -> String -> IO ()
ensure ok message = unless ok (fail message)

readJSON :: FromJSON a => FilePath -> IO a
readJSON path = withBinaryFile path ReadMode $ \handle -> do
  let limit = 8 * 1024 * 1024
  bytes <- B.hGet handle (limit + 1)
  ensure (B.length bytes <= limit) (path ++ ": JSON exceeds 8 MiB")
  either (fail . ((path ++ ": ") ++)) pure (eitherDecodeStrict' bytes)

validate :: URI -> IO URI
validate uri = do
  let publicName host = '.' `elem` host && any isAlpha (reverse (takeWhile (/= '.') (reverse host))) &&
        all (\ch -> isAscii ch && (isAlphaNum ch || ch == '.' || ch == '-')) host
      good auth = null (uriUserInfo auth) && uriPort auth `elem` ["", ":443"] &&
                  publicName (uriRegName auth)
  ensure (uriScheme uri == "https:" && maybe False good (uriAuthority uri))
    "Expected an anonymous HTTPS URL with a DNS name and the default port"
  pure uri

absolute :: String -> IO URI
absolute text = maybe (fail ("Invalid absolute URL " ++ show text)) validate (parseURI text)

resolve :: URI -> String -> IO URI
resolve base text = maybe (fail ("Invalid URL reference " ++ show text))
  (validate . (`relativeTo` base)) (parseURIReference text)

withoutFragment :: URI -> URI
withoutFragment uri = uri {uriFragment = ""}

isRedirect :: Int -> Bool
isRedirect code = code `elem` [301,302,303,307,308]

follow :: Fetch -> URI -> IO (URI, Reply)
follow fetch = visit (0 :: Int) Set.empty
  where
    visit redirects visited uri = do
      let request = withoutFragment uri
      ensure (Set.notMember request visited) ("Redirect loop at " ++ show request)
      reply@(Reply code _ location _) <- fetch request
      -- A relative Location without a fragment inherits the original target.
      if isRedirect code then do
        ensure (redirects < 5) ("Redirect limit exceeded at " ++ show request)
        target <- maybe (fail ("Missing Location at " ++ show request)) (resolve request) location
        let next = if maybe False ('#' `elem`) location then target
                   else target {uriFragment = uriFragment uri}
        visit (redirects + 1) (Set.insert request visited) next
      else do
        ensure (code == 200) $
          (if code `elem` [404,410] then "Missing page" else "Unexpected response") ++
          " HTTP " ++ show code ++ " at " ++ show request
        pure (uri, reply)

html :: URI -> Reply -> IO [(String, [(String,String)])]
html uri (Reply _ contentType _ bytes) = do
  let media = map toLower (takeWhile (\x -> x /= ';' && x /= ' ') contentType)
  ensure (media `elem` ["text/html", "application/xhtml+xml"]) $
    "Expected rendered HTML at " ++ show uri ++ ", received " ++ show contentType
  markup <- either (const (fail ("Invalid UTF-8 at " ++ show uri))) pure (UTF8.decodeUtf8' bytes)
  pure [(name, attrs) | TagOpen name attrs <- canonicalizeTags (parseTags (T.unpack markup))]

checkAnchor :: URI -> Maybe String -> [(String, [(String,String)])] -> IO ()
checkAnchor uri override tags = do
  let fragment = percentDecode (drop 1 (uriFragment uri))
  case (fragment, override) of
    ("", Nothing) -> pure ()
    ("", Just _) -> fail "anchorId requires a fragment in the expected final URL"
    (_, _) -> do
      let anchor = maybe fragment id override
          matching (name, attrs) = lookup "id" attrs == Just anchor ||
                                    (name == "a" && lookup "name" attrs == Just anchor)
      ensure (not (null anchor) && any matching tags) $
        "Missing rendered anchor " ++ show anchor ++ " at " ++ show uri

checkFinal :: URI -> URI -> IO ()
checkFinal expected actual = ensure (actual == expected) $
  "Unexpected final URL or revision. Expected " ++ show expected ++ ", got " ++ show actual

checkPublished :: FilePath -> Maybe FilePath -> IO ()
checkPublished policyFile fixtureFile = do
  result <- timeout 30000000 $ do
    Policy entry entryFinal allowed targets <- readJSON policyFile
    start <- absolute entry
    final <- absolute entryFinal
    permitted <- Set.fromList <$> traverse absolute allowed
    ensure (not (null targets) && length targets <= 24) "Supply between 1 and 24 links"
    ensure (all (null . uriFragment) permitted) "Allowed request URLs must omit fragments"
    transport <- case fixtureFile of
      Just file -> do
        responses <- readJSON file
        pure $ \uri -> maybe (fail ("No offline response for " ++ show uri)) pure
          (Map.lookup (show uri) responses)
      Nothing -> do
        manager <- HTTP.newManager (HTTP.managerSetProxy HTTP.noProxy tlsManagerSettings)
        pure (fetchLive manager)
    cache <- newIORef Map.empty
    requests <- newIORef (0 :: Int)
    let fetch uri = do
          ensure (Set.member uri permitted) ("Request URL is outside the allowlist: " ++ show uri)
          known <- readIORef cache
          case Map.lookup uri known of
            Just reply -> pure reply
            Nothing -> do
              attempted <- readIORef requests
              ensure (attempted < 32) "Request budget exhausted"
              modifyIORef' requests (+1)
              reply@(Reply _ _ _ body) <- transport uri
              ensure (B.length body <= maxBody) ("Response exceeds 2 MiB at " ++ show uri)
              modifyIORef' cache (Map.insert uri reply)
              pure reply
    (landed, response) <- follow fetch start
    checkFinal final landed
    tags <- html landed response
    checkAnchor landed Nothing tags
    base <- case find (\(name, attrs) -> name == "base" && any ((== "href") . fst) attrs) tags of
      Just (_, attrs) | Just href <- lookup "href" attrs -> resolve landed href
      _ -> pure landed
    let hrefs = Set.fromList [href | (tag, attrs) <- tags, tag == "a", Just href <- [lookup "href" attrs]]
    failures <- traverse (\(Target href expected override) -> do
      checked <- tryIOError $ do
        ensure (Set.member href hrefs) ("Link absent from rendered entry: " ++ show href)
        wanted <- absolute expected
        target <- resolve base href
        (actual, reply) <- follow fetch target
        checkFinal wanted actual
        when (not (null (uriFragment actual)) || override /= Nothing) $
          html actual reply >>= checkAnchor actual override
      pure (either (\err -> [href ++ ": " ++ ioeGetErrorString err]) (const []) checked)) targets
    ensure (all null failures) (intercalate "\n" (concat failures))
    putStrLn ("PASS published navigation for " ++ show (length targets) ++ " links")
  ensure (result == Just ()) "Published navigation exceeded its 30-second deadline"

fetchLive :: HTTP.Manager -> Fetch
fetchLive manager uri = action `catch` \err -> fail (show uri ++ ": " ++ show (err :: HTTP.HttpException))
  where
    action = do
      request <- HTTP.parseRequest (show uri)
      let anonymous = request
            { HTTP.redirectCount = 0
            , HTTP.cookieJar = Nothing
            , HTTP.responseTimeout = HTTP.responseTimeoutMicro 5000000
            , HTTP.checkResponse = \_ _ -> pure ()
            , HTTP.decompress = const False
            , HTTP.requestHeaders = [("Accept-Encoding", "identity"), ("User-Agent", "bbb-haddock-bundles")]
            }
      HTTP.withResponse anonymous manager $ \response -> do
        let code = statusCode (HTTP.responseStatus response)
            headers = HTTP.responseHeaders response
            header key = C.unpack <$> lookup key headers
        body <- if code == 200 then do
          ensure (header "Content-Encoding" `elem` [Nothing, Just "identity"])
            ("Unexpected content encoding at " ++ show uri)
          readBody (HTTP.responseBody response) maxBody []
          else pure B.empty
        pure (Reply code (maybe "" id (header "Content-Type")) (header "Location") body)
    readBody reader remaining chunks = do
      chunk <- HTTP.brRead reader
      ensure (B.length chunk <= remaining) ("Response exceeds 2 MiB at " ++ show uri)
      if B.null chunk then pure (B.concat (reverse chunks))
        else readBody reader (remaining - B.length chunk) (chunk:chunks)
