{-# LANGUAGE OverloadedStrings #-}

module DocLinks (Links(..), parsePage, reference, localTarget, percentDecode, localReference, unescapeHtml) where

import Control.Monad (unless)
import qualified Data.ByteString.Char8 as BS
import qualified Data.ByteString.Lazy as LBS
import Data.Char (chr, digitToInt, isAlpha, isAlphaNum, isAscii, isHexDigit, isNumber, isLetter, ord, toLower)
import Data.List (find, dropWhileEnd, isPrefixOf, isSuffixOf, stripPrefix)
import Data.Maybe (fromMaybe)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import qualified Data.Text as T
import qualified Data.Text.Encoding as UTF8
import Data.Text.Encoding.Error (lenientDecode)
import qualified Data.Text.IO as Text
import System.Directory (canonicalizePath)
import System.FilePath (isAbsolute, makeRelative, splitDirectories, takeDirectory, takeExtension, (</>))
import System.IO.Error (catchIOError, ioeGetErrorString)
import System.Process (readProcess)
import Text.HTML.TagSoup (Tag(..), canonicalizeTags, parseTags)
import Text.HTML.TagSoup.Entity (lookupEntity)
import Text.Read (readMaybe)
import qualified Text.XML as XML

data Links = Links { urls :: Set.Set String, ids :: Set.Set String }
  deriving (Eq, Show)

instance Semigroup Links where
  Links a b <> Links c d = Links (a <> c) (b <> d)

instance Monoid Links where
  mempty = Links mempty mempty

links :: [String] -> [String] -> Links
links references anchors = Links (Set.fromList (filter (not . null) references))
  (Set.fromList (filter (not . null) anchors))

parsePage :: FilePath -> IO Links
parsePage path = case map toLower (takeExtension path) of
  ".css" -> (\text -> links (stylesheetUrls (T.unpack text)) []) <$> Text.readFile path
  ".svg" -> do
    bytes <- LBS.readFile path
    either (fail . ((path ++ ": malformed SVG: ") ++) . show) pure (svgLinks bytes)
  ".md" -> do
    -- Feed UTF-8 through stdin. Passing a non-ASCII path in argv can lose
    -- characters under LC_ALL=C and even open a different file.
    input <- BS.readFile path
    source <- either (const (fail (path ++ ": invalid UTF-8 Markdown"))) pure (UTF8.decodeUtf8' input)
    let args = ["--unsafe"] ++ concatMap (\extension -> ["-e", extension])
          ["table", "autolink", "strikethrough", "tagfilter", "tasklist"]
    rendered <- catchIOError (readProcess "cmark-gfm" args (T.unpack source)) $ \err ->
      fail (path ++ ": cmark-gfm: " ++ ioeGetErrorString err)
    pure (htmlLinks True rendered)
  _ -> htmlLinks False . T.unpack <$> Text.readFile path

htmlLinks :: Bool -> String -> Links
htmlLinks markdown = go 0 False Nothing mempty . canonicalizeTags . parseTags
  where
    go :: Int -> Bool -> Maybe String -> Links -> [Tag String] -> Links
    go _ _ _ found [] = found
    go svg style heading found (tag : rest) = case tag of
      TagOpen name attrs ->
        let depth = svg + if name == "svg" then 1 else 0
            -- HTML keeps the first occurrence of a repeated attribute.
            values = Map.fromList (reverse attrs)
            at key = Map.findWithDefault "" key values
            targets = [at "href", at "src"] ++
              [at "xlink:href" | depth > 0, Map.notMember "href" values] ++
              [at "data" | name == "object"] ++
              (if name `elem` ["img","source"] then srcset (at "srcset") else []) ++
              (if depth > 0 then styleUrls values else stylesheetUrls (at "style"))
            anchors = at "id" : [at "name" | name == "a"]
        in go depth (style || name == "style") (if markdown && headingTag name then Just "" else heading)
             (found <> links targets anchors) rest
      TagText body -> go svg style ((++ body) <$> heading)
        (found <> if style then links (stylesheetUrls body) [] else mempty) rest
      TagClose name
        | headingTag name, Just text <- heading ->
            let slug = map (\x -> if x == ' ' then '-' else x)
                       (filter (\x -> x `elem` (" -_" :: String) || isLetter x || isNumber x) (map toLower text))
                options = slug : [slug ++ "-" ++ show n | n <- [1 :: Int ..]]
                unique = fromMaybe slug (find (`Set.notMember` ids found) options)
            in go svg style Nothing found {ids = Set.insert unique (ids found)} rest
        | otherwise -> go (if name == "svg" then max 0 (svg - 1) else svg)
                           (style && name /= "style") heading found rest
      _ -> go svg style heading found rest
    headingTag name = name `elem` ["h1","h2","h3","h4","h5","h6"]

styleUrls :: Map.Map String String -> [String]
styleUrls attrs = concatMap stylesheetUrls
  [value | (name, value) <- Map.toList attrs, name `elem` properties]
  where
    properties = ["style","fill","stroke","filter","clip-path","mask","cursor","marker",
                  "marker-start","marker-mid","marker-end"]

svgLinks :: LBS.ByteString -> Either String Links
svgLinks bytes = do
  doc <- either (Left . show) Right (XML.parseLBS XML.def bytes)
  let prologue = XML.documentPrologue doc
  unless (XML.prologueDoctype prologue == Nothing) (Left "SVG document types are unsupported")
  let pis = XML.prologueBefore prologue ++ XML.prologueAfter prologue
  pure (foldMap stylesheet pis <> scan (XML.documentRoot doc))
  where
    stylesheet (XML.MiscInstruction instruction)
      | XML.instructionTarget instruction == "xml-stylesheet"
      , Right doc <- XML.parseLBS XML.def . LBS.fromStrict . UTF8.encodeUtf8 $
          "<stylesheet " <> XML.instructionData instruction <> "/>" =
            links [T.unpack value | (key, value) <- Map.toList (XML.elementAttributes (XML.documentRoot doc)),
                          XML.nameLocalName key == "href", XML.nameNamespace key == Nothing] []
    stylesheet _ = mempty
    scan el =
      let attrs = XML.elementAttributes el
          plain = Map.fromList [(T.unpack (XML.nameLocalName key), T.unpack value)
                    | (key, value) <- Map.toList attrs, XML.nameNamespace key == Nothing]
          legacy = [T.unpack value | (key, value) <- Map.toList attrs, XML.nameLocalName key == "href",
                                     XML.nameNamespace key == Just "http://www.w3.org/1999/xlink"]
          name = XML.elementName el
          svgStyle = XML.nameLocalName name == "style" &&
            XML.nameNamespace name `elem` [Nothing, Just "http://www.w3.org/2000/svg"]
          targets = maybe legacy (:[]) (Map.lookup "href" plain) ++ styleUrls plain ++
            (if svgStyle
               then stylesheetUrls (concatMap nodeText (XML.elementNodes el)) else [])
      in links targets (maybe [] (:[]) (Map.lookup "id" plain)) <>
         foldMap scan [child | XML.NodeElement child <- XML.elementNodes el]
    nodeText (XML.NodeContent text) = T.unpack text
    nodeText (XML.NodeElement element) = concatMap nodeText (XML.elementNodes element)
    nodeText _ = ""

-- The CSS scanner consumes comments and strings as tokens, so unrelated
-- literals never become links. The map tracks the start of image-set options.
stylesheetUrls :: String -> [String]
stylesheetUrls = scan False 0 Map.empty . normalize
  where
    normalize ('\r':'\n':xs) = '\n' : normalize xs
    normalize (x:xs) = (if x == '\r' || x == '\f' then '\n' else x) : normalize xs
    normalize [] = []
    scan :: Bool -> Int -> Map.Map Int Bool -> String -> [String]
    scan importing depth options input = case skipGap input of
      [] -> []
      x:xs
        | Just (quoted, rest) <- cssString (x:xs) ->
            [quoted | importing || Map.findWithDefault False depth options] ++ scan False depth reset rest
        | let (name, rest) = cssName (x:xs), not (null name) ->
            let lower = map toLower name
            in case rest of
              '(' : args
                | lower `elem` ["image-set","-webkit-image-set"] ->
                    scan False (depth + 1) (Map.insert (depth + 1) True reset) args
                | lower == "url", Just (target, after) <- cssUrl args ->
                    target : scan False depth reset after
              _ -> scan (lower == "@import") depth reset rest
        | x == '(' -> scan False (depth + 1) reset xs
        | x == ')' && depth > 0 -> scan False (depth - 1) (Map.delete depth options) xs
        | otherwise -> scan False depth (Map.adjust (const (x == ',')) depth options) xs
      where reset = Map.adjust (const False) depth options

cssSpace :: Char -> Bool
cssSpace x = x `elem` (" \t\n" :: String)

skipGap :: String -> String
skipGap s = case dropWhile cssSpace s of
  '/' : '*' : rest -> skipGap (endComment rest)
  rest -> rest
  where
    endComment ('*':'/':xs) = xs
    endComment (_:xs) = endComment xs
    endComment [] = []

escapeCss :: String -> Maybe (String, String)
escapeCss [] = Nothing
escapeCss ('\n':xs) = Just ("", xs)
escapeCss input@(x:xs)
  | not (isHexDigit x) = Just ([x], xs)
  | otherwise =
      let digits = take 6 (takeWhile isHexDigit input)
          codepoint = foldl' (\acc d -> acc * 16 + digitToInt d) 0 digits
          after = drop (length digits) input
          rest = case after of y:ys | cssSpace y -> ys; _ -> after
          value = if codepoint == 0 || codepoint > 0x10ffff || codepoint `elem` [0xd800..0xdfff]
                    then '\xfffd' else chr codepoint
      in Just ([value], rest)

cssString :: String -> Maybe (String, String)
cssString (quote:xs) | quote == '\'' || quote == '"' = loop [] xs
  where
    loop acc (x:rest)
      | x == quote = Just (reverse acc, rest)
      | x == '\\' = do
          (decoded, after) <- escapeCss rest
          loop (reverse decoded ++ acc) after
      | x /= '\n' = loop (x:acc) rest
    loop _ _ = Nothing
cssString _ = Nothing

cssName :: String -> (String, String)
cssName ('@':xs) = case cssName xs of
  (name@(_:_), rest) -> ('@':name, rest)
  _ -> ("", '@':xs)
cssName s = loop [] s
  where
    loop acc ('\\':rest@(x:_)) | x /= '\n', Just (decoded, after) <- escapeCss rest =
      loop (reverse decoded ++ acc) after
    loop acc (x:xs) | x `elem` ("-_" :: String) || (isAscii x && isAlphaNum x) || ord x >= 128 =
      loop (x:acc) xs
    loop acc rest = (reverse acc, rest)

cssUrl :: String -> Maybe (String, String)
cssUrl text = case cssString trimmed of
  Just (target, rest) -> close target (skipGap rest)
  Nothing -> bare [] trimmed
  where
    trimmed = dropWhile cssSpace text
    close target (')':rest) = Just (target, rest)
    close _ _ = Nothing
    bare acc ('\\':xs@(x:_)) | x /= '\n' = do
      (decoded, after) <- escapeCss xs
      bare (reverse decoded ++ acc) after
    bare acc (x:xs) | x > ' ' && x /= '\DEL' && x `notElem` ("\"'()\\" :: String) = bare (x:acc) xs
    bare acc rest = close (reverse acc) (dropWhile cssSpace rest)

srcset :: String -> [String]
srcset s = case span (not . htmlSpace) (dropWhile (\x -> x == ',' || htmlSpace x) s) of
  ("", _) -> []
  (url, rest)
    | "," `isSuffixOf` url -> dropWhileEnd (== ',') url : srcset rest
    | otherwise -> let (desc, next) = descriptors rest
                   in [url | valid (descriptorWords desc)] ++ srcset next
  where
    htmlSpace x = x `elem` (" \t\r\n\f" :: String)
    descriptorWords text = case dropWhile htmlSpace text of
      [] -> []
      content -> let (word, rest) = break htmlSpace content in word : descriptorWords rest
    descriptors [] = ("", "")
    descriptors (',':xs) = ("", xs)
    descriptors ('(':xs) =
      let (inside, end) = break (== ')') xs
          (next, rest) = descriptors (drop 1 end)
      in ('(' : inside ++ ')' : next, rest)
    descriptors (x:xs) = let (next, rest) = descriptors xs in (x:next, rest)
    valid values =
      let kinds = map last values
      in all validDescriptor values && (Set.fromList kinds, length kinds) `elem`
         [(Set.empty,0),(Set.singleton 'w',1),(Set.singleton 'x',1),(Set.fromList "wh",2)]
    validDescriptor value = case reverse value of
      kind : reversed | kind `elem` ['w','h'] ->
        not (null reversed) && all asciiDigit reversed && any (/= '0') reversed
      'x' : reversed -> case readMaybe (density (reverse reversed)) :: Maybe Double of
        Just n -> n >= 0 && not (isInfinite n || isNaN n)
        Nothing -> False
      _ -> False
    asciiDigit x = x >= '0' && x <= '9'
    density ('.':xs) = '0':'.':xs
    density ('-':xs) = '-':density xs
    density xs | all (\x -> asciiDigit x || x `elem` ("eE+.-" :: String)) xs = xs
               | otherwise = ""

-- Keep URI syntax separate from file-system resolution. Some checked links
-- use literal UTF-8 filenames and spaces, as well as percent escapes.
cleanUrl :: String -> String
cleanUrl = filter (`notElem` ("\r\n\t" :: String)) . dropWhileEnd (<= ' ') . dropWhile (<= ' ')

reference :: String -> (String, String, Bool)
reference url =
  let (queryPath, fragment) = break (== '#') (cleanUrl url)
      path = takeWhile (/= '?') queryPath
      (scheme, after) = break (== ':') path
      hasScheme = case scheme of
        x:xs -> isAscii x && isAlpha x && all (\c -> isAscii c && (isAlphaNum c || c `elem` ("+-." :: String))) xs &&
                ":" `isPrefixOf` after
        [] -> False
      unqualified = if hasScheme then drop 1 after else path
      authority = stripPrefix "//" unqualified
      uriPath = maybe unqualified (dropWhile (/= '/')) authority
  in (uriPath, drop 1 fragment, hasScheme || maybe False (const True) authority)

localTarget :: FilePath -> FilePath -> String -> String -> IO FilePath
localTarget root page original path = do
  target <- canonicalizePath (if null path then page else takeDirectory page </> percentDecode path)
  let relative = makeRelative root target
  unless (not (isAbsolute relative) && ".." `notElem` splitDirectories relative) $
    fail (makeRelative root page ++ " links outside the bundle: " ++ original)
  pure target

-- Split before decoding so escaped '#' and '?' remain filename characters.
-- Do not map malformed UTF-8 onto a different, existing filename.
localReference :: String -> Either String (Maybe (FilePath, String))
localReference url
  | "file:" `isPrefixOf` map toLower cleaned = Left "file URI"
  -- An empty authority (///path, //?query or //#fragment) must not
  -- exempt an absolute path from the standalone root boundary.
  | Just rest <- stripPrefix "//" cleaned
  , null (takeWhile (`notElem` ("/?#" :: String)) rest) = Left "absolute local path"
  | external = Right Nothing
  | otherwise = do
      file <- decode path
      name <- decode fragment
      pure (Just (file, name))
  where
    cleaned = cleanUrl url
    (path, fragment, external) = reference url
    decode part = case UTF8.decodeUtf8' (percentBytes part) of
      Left _ -> Left "invalid UTF-8 escape"
      Right text | T.any (== '\0') text -> Left "NUL in link"
                 | otherwise -> Right (T.unpack text)

percentDecode :: String -> String
percentDecode input
  | '%' `notElem` input = input
  | otherwise = T.unpack (UTF8.decodeUtf8With lenientDecode (percentBytes input))

percentBytes :: String -> BS.ByteString
percentBytes = BS.pack . bytes . BS.unpack . UTF8.encodeUtf8 . T.pack
  where
    bytes ('%':a:b:xs) | isHexDigit a && isHexDigit b = chr (16 * digitToInt a + digitToInt b) : bytes xs
    bytes (x:xs) = x : bytes xs
    bytes [] = []

unescapeHtml :: String -> String
unescapeHtml ('&':xs) =
  let (name, rest) = span (\c -> isAscii c && (isAlphaNum c || c == '#')) xs
  in case lookupEntity name of
      Just value -> value ++ unescapeHtml (case rest of ';':ys -> ys; _ -> rest)
      Nothing -> '&' : unescapeHtml xs
unescapeHtml (x:xs) = x : unescapeHtml xs
unescapeHtml [] = []
