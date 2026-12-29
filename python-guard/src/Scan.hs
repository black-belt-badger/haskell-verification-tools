module Scan (scan) where

import qualified Data.ByteString as B
import Data.Char (isDigit, isSpace, toLower)
import Data.List (isInfixOf, isPrefixOf, isSuffixOf, stripPrefix, tails)
import qualified Data.Text as T
import qualified Data.Text.Encoding as T
import Data.Text.Encoding.Error (lenientDecode)
import System.FilePath (takeExtension, takeFileName, splitDirectories)
import Inventory (Key(..))

scan :: String -> FilePath -> B.ByteString -> [(Key,Int)]
scan origin name bytes
  | source = [hit 1 "file" "source" ext]
  | B.elem 0 bytes = []
  | (_,first):_ <- numbered, Just shebang <- stripPrefix "#!" first,
    any interpreter (words shebang) = [hit 1 "shebang" "source" (unwords (words shebang))]
  | haskell = [hit n kind (if runtime then "runtime" else "verification") cmd
              | (n,kind,cmd) <- processCalls numbered]
  | otherwise = concatMap inspect (continued numbered)
  where
    ext = map toLower (takeExtension name)
    source = ext `elem` [".py",".pyw",".pyi",".pyz",".pyc",".ipynb"]
    base = takeFileName name
    numbered = zip [1..] (lines (T.unpack (T.decodeUtf8With lenientDecode bytes)))
    haskell = ext `elem` [".hs",".lhs",".hsc"]
    docs = ext `elem` [".md",".mdx",".rst",".adoc",".txt"]
    workflow = ext `elem` [".yml",".yaml"] && base /= "package.yaml"
    manifest = base == "package.yaml" || ext == ".cabal"
    script = ext `elem` [".sh",".bash",".zsh",".fish",".mk"] || null ext ||
             base `elem` ["Makefile","Dockerfile"] || case numbered of
               (_,s):_ -> "#!" `isPrefixOf` s
               [] -> False
    runtime = any (`elem` ["app","src"]) (splitDirectories name)
    hit n kind stage cmd = (Key origin name kind stage cmd,n)
    inspect (n,line)
      | null s || "#" `isPrefixOf` s || "--" `isPrefixOf` s = []
      | docs = [hit n "example" "documentation" cmd
               | fragment <- documented s, cmd <- commands fragment]
      | workflow, Just action <- stripPrefix "uses:" field,
        "actions/setup-python@" `isPrefixOf` unquote (trim action) =
          [hit n "action" "setup" (unquote (trim action))]
      | workflow, Just shell <- stripPrefix "shell:" field, any interpreter (words (unquote (trim shell))) =
          [hit n "shell" "setup" (unwords (words shell))]
      | manifest = [hit n "package" "manifest" f | f <- words (map punctuation (takeWhile (/='#') s)),
                     any (`isSuffixOf` f) [".py",".pyw",".pyi",".pyz"]]
      | workflow || script =
          [hit n (if workflow then "workflow" else "shell") stage cmd
          | cmd <- commands executable]
      | otherwise = []
      where
        s = dropWhile isSpace line
        field = maybe s (dropWhile isSpace) (stripPrefix "- " s)
        executable = if workflow then maybe field (unquote . trim) (stripPrefix "run:" field) else s
        stage | "install" `isInfixOf` s || "bootstrap" `isInfixOf` name = "setup"
              | "packaging" `elem` splitDirectories name = "package"
              | otherwise = "verification"
    trim = reverse . dropWhile isSpace . reverse . dropWhile isSpace
    punctuation c | c `elem` ",[]\"'" = ' '
                  | otherwise = c

-- Preserve the first physical line for shell continuations.
continued :: [(Int,String)] -> [(Int,String)]
continued ((n,s):(_,t):xs) | "\\" `isSuffixOf` s = continued ((n,init s ++ t):xs)
continued (x:xs) = x : continued xs
continued [] = []

-- Avoid treating a link destination, a lone filename or a reference to
-- the upstream Python SDK as an example invocation.
documented :: String -> [String]
documented s = filter plausible (prompt : spans s)
  where
    prompt = case stripPrefix "$ " s of
      Just xs -> xs
      Nothing -> s
    plausible xs = case words xs of
      [one] -> "./" `isPrefixOf` one && ".py" `isSuffixOf` one
      tool:arg:_ | interpreter tool -> any (`isPrefixOf` arg) ["-","$","\"","'","<",">","/","."]
                                   || ".py" `isInfixOf` arg || "pip" `isPrefixOf` tool
      _ -> not ("](" `isInfixOf` xs)
    spans xs = case dropWhile (/='`') xs of
      _:rest -> case break (=='`') rest of
        (part,_:more) -> part : spans more
        _ -> []
      _ -> []

interpreter :: String -> Bool
interpreter token = any matches ["python","pypy","pip"]
  where
    tool = takeFileName (unquote token)
    matches stem = case stripPrefix stem tool of
      Just suffix -> all (\c -> isDigit c || c == '.') suffix
      Nothing -> False

unquote :: String -> String
unquote s = case s of
  q:rest | q `elem` "'\"", not (null rest), last rest == q -> init rest
  _ -> s

-- Split command boundaries outside quotes. Keep quoted arguments intact so
-- whitespace and semicolons in a -c program retain their meaning.
tokens :: String -> [String]
tokens = go Nothing []
  where
    emit [] rest = rest
    emit acc rest = reverse acc : rest
    go _ acc [] = emit acc []
    go quote acc ('\\':x:xs) | quote /= Just '\'' = go quote (x:'\\':acc) xs
    go quote acc (c:cs)
      | Just c == quote = go Nothing (c:acc) cs
      | quote /= Nothing = go quote (c:acc) cs
      | c `elem` "'\"" = go (Just c) (c:acc) cs
      | c == '#' && null acc = []
      | isSpace c = emit acc (go Nothing [] cs)
      | c `elem` ";&|()" = emit acc (";" : go Nothing [] cs)
      | otherwise = go Nothing (c:acc) cs

commands :: String -> [String]
commands = chunks . tokens
  where
    chunks [] = []
    chunks xs = let (before,after) = break (==";") xs
                in findCommand before ++ chunks (drop 1 after)
    findCommand [] = []
    findCommand xs@(x:rest)
      | interpreter (takeWhile (`notElem` "<>") x) || ".py" `isSuffixOf` unquote x = [unwords xs]
      | takeFileName x `elem` ["bash","sh","zsh"], "-c":body:_ <- rest = commands (unquote body)
      | x `elem` ["echo","printf","cat","grep","rg"] = []
      | x `elem` ["apt","apt-get","dnf","yum","apk","brew"] && "install" `elem` rest =
          [unwords xs | any (\v -> interpreter v || "python3-" `isPrefixOf` v) rest]
      | x `elem` ["env","exec","command","sudo","time","timeout","if","then","do","else",
                  "while","until","!","run","RUN","-"] || '=' `elem` x ||
        "-" `isPrefixOf` x || all isDigit x = findCommand rest
      | x == "stage" = findCommand (drop 2 rest) -- stage NAME TIMEOUT COMMAND ...
      | otherwise = []

-- Check literal process APIs rather than matching every mention of a Python
-- filename in Haskell strings or generated module headers.
processCalls :: [(Int,String)] -> [(Int,String,String)]
processCalls = concatMap parseCall . tails . lexemes 0
  where
    -- Lex one physical line at a time, carrying block comments and the
    -- token stream across lines. An unrelated bad token only skips its line.
    lexemes :: Int -> [(Int,String)] -> [(Int,String)]
    lexemes _ [] = []
    lexemes depth ((n,line):rest)
      | null s = lexemes depth rest
      | Just xs <- stripPrefix "{-" s = next (depth+1) xs
      | depth > 0, Just xs <- stripPrefix "-}" s = next (depth-1) xs
      | depth > 0 = next depth (drop 1 s)
      | "--" `isPrefixOf` s = lexemes 0 rest
      | [(token,xs)] <- lex s, not (null token) = (n,token) : next 0 xs
      | otherwise = lexemes 0 rest
      where
        s = dropWhile isSpace line
        next d xs = lexemes d ((n,xs):rest)
    parseCall ((n,f):(_,arg):args)
      | f `elem` ["proc","callProcess","readProcess","readProcessWithExitCode","rawSystem","spawnProcess"],
        "\"" `isPrefixOf` arg, interpreter arg || ".py" `isSuffixOf` unquote arg =
          [(n,f,unwords (arg : arguments (map snd args)))]
      | f `elem` ["shell","system","callCommand","spawnCommand"],
        [(cmd,"")] <- reads arg = [(n,f,c) | c <- commands cmd]
    parseCall _ = []
    arguments ("[":xs) = "[" : takeWhile (/="]") xs ++ ["]"]
    arguments _ = []
