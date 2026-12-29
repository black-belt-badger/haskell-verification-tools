module Workflow (pythonSteps, scalar) where

import Data.Char (isSpace)
import qualified Data.IntMap.Strict as IM
import Data.List (isPrefixOf, stripPrefix)
import Data.Maybe (fromMaybe, listToMaybe)

type Line = (Int, String)

-- Block-style Actions workflows. Resolve defaults at each mapping before
-- visiting its steps, since both shell and defaults may follow the run key.
-- A Python program is one launch. Its body isn't a list of shell commands.
pythonSteps :: (String -> Bool) -> [Line] -> IM.IntMap (Maybe String)
pythonSteps isPython = IM.fromList . walk "" . filter significant
  where
    significant (_,s) = case dropWhile isSpace s of
      [] -> False
      '#':_ -> False
      _ -> True
    walk inherited rows = concatMap visit fields
      where
        fields = blocks rows
        defaultShell = [scalar x | ((_, "defaults:"), settings) <- fields,
                         ((_, "run:"), options) <- blocks settings,
                         ((_, name), _) <- blocks options, Just x <- [stripPrefix "shell:" name]]
        overrides = [scalar x | ((_, name), _) <- fields, Just x <- [stripPrefix "shell:" name]]
        shell = fromMaybe inherited (listToMaybe (overrides ++ defaultShell))
        visit ((n,name),body)
          | name == "defaults:" = []
          | Just first <- stripPrefix "- " name = walk shell ((n,"  " ++ first) : body)
          | Just program <- stripPrefix "run:" name =
              if any isPython (words shell)
                then (n,Just (shell ++ " " ++ scalar program ++ unlinesWithPrefix body))
                     : [(i,Nothing) | (i,_) <- body]
                else []
          | otherwise = walk shell body
    unlinesWithPrefix = concatMap (('\n':) . snd) . dedent

-- Keep source line numbers while grouping an indented mapping or list.
blocks :: [Line] -> [(Line,[Line])]
blocks [] = []
blocks ((n,s):rest) = ((n,drop width s),relative) : blocks siblings
  where
    width = indent s
    (children,siblings) = span ((> width) . indent . snd) rest
    relative = [(i,drop width line) | (i,line) <- children]

indent :: String -> Int
indent = length . takeWhile isSpace

dedent :: [Line] -> [Line]
dedent [] = []
dedent rows@((_,s):_) = [(n,drop (indent s) line) | (n,line) <- rows]

-- Strip a trailing YAML comment only outside a quoted scalar. Keep '#' in
-- quoted commands and ordinary arguments such as URLs.
scalar :: String -> String
scalar input = case dropWhile isSpace input of
  q:xs | q `elem` "'\"" -> quoted q xs
  xs -> reverse (dropWhile isSpace (reverse (plain xs)))
  where
    plain [] = []
    plain (x:xs) | isSpace x && "#" `isPrefixOf` xs = []
                 | otherwise = x : plain xs
    quoted _ [] = []
    quoted '\'' ('\'':'\'':rest) = '\'' : quoted '\'' rest
    quoted '"' ('\\':x:rest) | x `elem` "\\\"" = x : quoted '"' rest
    quoted q (x:xs) | q == x = []
                    | otherwise = x : quoted q xs
