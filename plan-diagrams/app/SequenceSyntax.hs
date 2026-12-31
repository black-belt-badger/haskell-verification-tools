module SequenceSyntax (token, sequenceInput) where

import Control.Monad (guard)
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as C
import Data.Char (isAscii, isAlphaNum, isDigit)
import Data.List (isPrefixOf, stripPrefix)
import qualified Data.Set as S

token :: String -> Bool
token [] = False
token text@(first:_) = isAlphaNum first &&
  all (\c -> isAscii c && (isAlphaNum c || c `elem` ("-_.+/" :: String))) text

-- Admit only the notation emitted by Sequence. All policy and style
-- directives are added here, outside the caller's source.
sequenceInput :: B.ByteString -> Maybe B.ByteString
sequenceInput source = case lines (C.unpack source) of
  "@startuml":title:rest | "@enduml":body <- reverse rest -> do
    case words title of
      ["title", scenario, "/", binding, "/", protocol] ->
        guard (all token [scenario,binding,protocol] && title == unwords (words title))
      _ -> Nothing
    let (people, events) = span ("participant " `isPrefixOf`) (reverse body)
    ids <- traverse participant people
    let aliases = S.fromList ids
    guard (length ids == S.size aliases && not (null ids))
    case reverse events of
      "end":arms | first:more <- reverse arms -> do
        let (initial, later) = break ("else " `isPrefixOf`) more
        guard (arm "par" first && validEvents aliases initial && not (null later))
        validateArms aliases later
      _ -> guard (validEvents aliases events)
    pure (C.pack (unlines (["@startuml", "skinparam defaultFontName DejaVu Sans", title] ++
                            people ++ events ++ ["@enduml"])))
  _ -> Nothing
  where
    participant line = do
      body <- stripPrefix "participant \"" line
      let (name, suffix) = break (== '"') body
      alias <- stripPrefix "\" as " suffix
      guard (token name && validAlias alias)
      pure alias
    validAlias ('p':first:rest) = first `elem` ['1'..'9'] && all isDigit rest
    validAlias _ = False
    arm keyword line = case words line of
      [tag, label] -> tag == keyword && token label && line == unwords [tag,label]
      _ -> False
    validateArms _ [] = Just ()
    validateArms aliases (heading:body) = do
      let (events, rest) = break ("else " `isPrefixOf`) body
      guard (arm "else" heading && validEvents aliases events)
      validateArms aliases rest
    validEvents aliases rows = not (null rows) && all (event aliases) rows
    event aliases line = canonical && case words line of
      [a,"->",b,":","request",method,'#':ident] -> pair a b && token method && token ident
      [a,"-->",b,":","reply",'#':ident] -> pair a b && token ident
      [a,"->",b,":","notification",method] -> pair a b && token method
      [a,"->",b,":","spawn"] -> pair a b
      ["note","over",a,":","exit"] -> S.member a aliases
      _ -> False
      where
        canonical = line == unwords (words line)
        pair a b = a /= b && S.member a aliases && S.member b aliases
