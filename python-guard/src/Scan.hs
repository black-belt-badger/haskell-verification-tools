module Scan (scan) where

import qualified Data.ByteString as B
import qualified Data.IntMap.Strict as IM
import Data.Char (isAlpha, isDigit, isSpace, toLower)
import Data.List (isInfixOf, isPrefixOf, isSuffixOf, stripPrefix, tails)
import qualified Data.Text as T
import qualified Data.Text.Encoding as T
import Data.Text.Encoding.Error (lenientDecode)
import System.FilePath (takeExtension, takeFileName, splitDirectories)
import Inventory (Key(..))
import Workflow (pythonSteps, scalar)

scan :: String -> FilePath -> B.ByteString -> [(Key,Int)]
scan origin name bytes
  | source = [hit 1 "file" "source" ext]
  | B.elem 0 bytes = []
  | (_,first):_ <- numbered, Just shebang <- stripPrefix "#!" first,
    any interpreter (words shebang) = [hit 1 "shebang" "source" (unwords (words shebang))]
  | haskell = [hit n kind (if runtime then "runtime" else "verification") cmd
              | (n,kind,cmd) <- processCalls numbered]
  | otherwise = concatMap inspect logicalLines
  where
    ext = map toLower (takeExtension name)
    source = ext `elem` [".py",".pyw",".pyi",".pyz",".pyc",".ipynb"]
    base = takeFileName name
    numbered = zip [1..] (lines (T.unpack (T.decodeUtf8With lenientDecode bytes)))
    haskell = ext `elem` [".hs",".lhs",".hsc"]
    docs = ext `elem` [".md",".mdx",".rst",".adoc",".txt"]
    workflow = ext `elem` [".yml",".yaml"] && base /= "package.yaml"
    pythonRuns = pythonSteps interpreter numbered
    manifest = base == "package.yaml" || ext == ".cabal"
    script = ext `elem` [".sh",".bash",".zsh",".fish",".mk"] || null ext ||
             base `elem` ["Makefile","Dockerfile"] || case numbered of
               (_,s):_ -> "#!" `isPrefixOf` s
               [] -> False
    logicalLines
      | workflow || script = shellLines (continued numbered)
      | otherwise = continued numbered
    runtime = any (`elem` ["app","src"]) (splitDirectories name)
    hit n kind stage cmd = (Key origin name kind stage cmd,n)
    inspect (n,line)
      | null s || "#" `isPrefixOf` s || "--" `isPrefixOf` s = []
      | workflow, Just program <- IM.lookup n pythonRuns =
          [hit n "workflow" "verification" cmd | Just cmd <- [program]]
      | docs = [hit n "example" "documentation" cmd
               | fragment <- documented s, cmd <- commands fragment]
      | workflow, Just action <- stripPrefix "uses:" field,
        "actions/setup-python@" `isPrefixOf` scalar action =
          [hit n "action" "setup" (scalar action)]
      | workflow, Just shell <- stripPrefix "shell:" field, any interpreter (words (scalar shell)) =
          [hit n "shell" "setup" (unwords (words (scalar shell)))]
      | manifest = [hit n "package" "manifest" f | f <- words (map punctuation (takeWhile (/='#') s)),
                     any (`isSuffixOf` f) [".py",".pyw",".pyi",".pyz"]]
      | workflow || script =
          [hit n (if workflow then "workflow" else "shell") (stage cmd) cmd
          | cmd <- commands executable]
      | otherwise = []
      where
        s = dropWhile isSpace line
        field = maybe s (dropWhile isSpace) (stripPrefix "- " s)
        executable
          | workflow = maybe field scalar (stripPrefix "run:" field)
          | base == "Makefile" || ext == ".mk" = dropWhile (`elem` "@+-") s
          | otherwise = s
        stage cmd
          | "install" `elem` words cmd || "bootstrap" `isInfixOf` name = "setup"
          | "packaging" `elem` splitDirectories name = "package"
          | otherwise = "verification"
    punctuation c | c `elem` ",[]\"'" = ' '
                  | otherwise = c

-- Preserve the first physical line for shell continuations.
continued :: [(Int,String)] -> [(Int,String)]
continued ((n,s):(_,t):xs)
  | "\\" `isSuffixOf` s, joinsNext s = continued ((n,init s ++ t):xs)
continued (x:xs) = x : continued xs
continued [] = []

-- A backslash inside a comment or an escaped backslash cannot join
-- two commands. In particular it must never swallow the next workflow step.
joinsNext :: String -> Bool
joinsNext = go Nothing True
  where
    go q _ "\\" = q /= Just '\''
    go q _ ('\\':_:xs) | q /= Just '\'' = go q False xs
    go q boundary (x:xs)
      | Just x == q = go Nothing False xs
      | q /= Nothing = go q False xs
      | x `elem` "'\"" = go (Just x) False xs
      | x == '#' && boundary = False
      | otherwise = go Nothing (isSpace x) xs
    go _ _ [] = False

-- Quoted here-documents sent to cat are literal data. Leave shell
-- here-documents (e.g. sh <<'EOF') visible to the command scanner.
shellLines :: [(Int,String)] -> [(Int,String)]
shellLines [] = []
shellLines (line@(_,s):rest) = line : shellLines following
  where
    following
      | "cat" `isPrefixOf` dropWhile isSpace s, "cat":args <- tokens s
      , delim:_ <- [unquote d | arg <- args, Just d <- [stripPrefix "<<" arg],
                    q:_:_ <- [d], q `elem` "'\"", last d == q]
      , _:after <- dropWhile ((/= delim) . snd) rest = after
      | otherwise = rest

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
    -- A double-quoted substitution still launches a process. Keep the
    -- entire argument in the outer key and count the inner calls separately.
    go quote acc ('$':'(':xs) | quote /= Just '\'' =
      let (body,rest) = substitution [] Nothing [] xs
      in go quote (')' : reverse body ++ "($" ++ acc) rest ++ (";" : tokens body)
    go quote acc (c:cs)
      | Just c == quote = go Nothing (c:acc) cs
      | quote /= Nothing = go quote (c:acc) cs
      | c `elem` "'\"" = go (Just c) (c:acc) cs
      | c == '#' && null acc = []
      | isSpace c = emit acc (go Nothing [] cs)
      | c `elem` ";&|()" = emit acc (";" : go Nothing [] cs)
      | otherwise = go Nothing (c:acc) cs

    substitution _ _ acc [] = (reverse acc,[])
    substitution stack q acc ('\\':x:xs) | q /= Just '\'' =
      substitution stack q (x:'\\':acc) xs
    substitution stack q acc ('$':'(':xs) | q /= Just '\'' =
      substitution (q:stack) Nothing ('(':'$':acc) xs
    substitution stack q acc (c:cs)
      | Just c == q = next Nothing
      | q /= Nothing = next q
      | c `elem` "'\"" = next (Just c)
      | c == '(' = substitution (Nothing:stack) Nothing (c:acc) cs
      | c == ')' = case stack of
          [] -> (reverse acc,cs)
          outer:rest -> substitution rest outer (c:acc) cs
      | otherwise = next Nothing
      where next q' = substitution stack q' (c:acc) cs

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
        [(exe,"")] <- reads arg =
          let argv = arguments (map snd args)
              literals = [value | token <- argv, [(value,"")] <- [reads token]]
              direct = interpreter exe || ".py" `isSuffixOf` exe
              isOption x = '=' `elem` x || "-" `isPrefixOf` x
          in case (takeFileName exe,literals) of
            ("env",xs) | tool:_ <- dropWhile isOption xs, interpreter tool ->
              [(n,f,unwords (arg : argv))]
            (sh,"-c":cmd:_) | sh `elem` ["sh","bash","zsh"] ->
              [(n,f,unwords [arg,"-c",c]) | c <- commands cmd]
            _ -> [(n,f,unwords (arg : argv)) | direct]
      | f `elem` ["shell","system","callCommand","spawnCommand"],
        [(cmd,"")] <- reads arg = [(n,f,c) | c <- commands cmd]
    parseCall _ = []
    arguments ("[":xs) = "[" : takeWhile (/="]") xs ++ ["]"]
    arguments (x@(c:_):_) | isAlpha c || c == '_' = [x]
    arguments _ = []
