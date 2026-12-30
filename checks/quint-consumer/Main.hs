{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import Control.Concurrent (MVar, newEmptyMVar, putMVar, takeMVar)
import Control.Concurrent.Async (concurrently)
import Control.Monad (unless, when)
import Data.Aeson (Object, Value, eitherDecodeStrict', encode, object, withObject, (.:), (.=))
import Data.Aeson.Types (Parser, parseEither)
import qualified Data.ByteString.Char8 as BS
import qualified Data.ByteString.Lazy as BL
import qualified Data.Text as T
import Data.Text.Encoding (encodeUtf8)
import GHC.Clock (getMonotonicTimeNSec)
import System.Directory (doesDirectoryExist, doesPathExist)
import System.Exit (ExitCode(..))
import System.Timeout (timeout)
import Verification.Quint

errors :: Result -> [BS.ByteString]
errors = filter ("Error:" `BS.isPrefixOf`) . BS.lines . diagnostics

safe :: Result -> Bool
safe r = exitCode r == ExitSuccess && coverage r == Just (Coverage 4 3 0)
  && null (errors r) && traceJSON r == Nothing
  && "Model checking completed. No error has been found." `elem` BS.lines (diagnostics r)

type State = (Int, Value)

path :: [State]
path = [(n + 1, object ["level" .= n]) | n <- [0..2]]

-- TLC records the numbered states twice. Each action must connect the
-- adjacent states in the reported path, in the same order.
checkTrace :: Value -> Parser ()
checkTrace = withObject "TLC trace" $ \trace -> do
  vars <- trace .: "vars" :: Parser [String]
  unless (vars == ["level"]) $ fail "unexpected trace variables"
  counterexample <- trace .: "counterexample"
  observed <- counterexample .: "state"
  unless (observed == path) $ fail ("unexpected states: " ++ show observed)
  actions <- counterexample .: "action" :: Parser [(State, Object, State)]
  edges <- mapM edge actions
  unless (edges == zip path (drop 1 path)) $ fail "actions contradict the state path"
  where
    edge (from, action, to) = do
      name <- action .: "name" :: Parser String
      location <- action .: "location"
      source <- location .: "module" :: Parser String
      unless (name == ":=" && source == "Beacon") $ fail "unexpected trace action"
      pure (from, to)

witness :: Result -> Either String ()
witness r = do
  unless (exitCode r == ExitFailure 12) $ Left "expected exit 12"
  unless (errors r == ["Error: Invariant belowTwo is violated.",
                       "Error: The behavior up to this point is:"]) $ Left "wrong violation"
  bytes <- maybe (Left "missing trace") Right (traceJSON r)
  eitherDecodeStrict' bytes >>= parseEither checkTrace

verify :: Model -> IO ()
verify model = do
  let run name = runCheck model (Check "init" "step" [name] ["-workers","1","-fp","0","-seed","1"])
      reject r reason = fail (reason ++ " (" ++ show (exitCode r) ++ ")\n" ++ BS.unpack (diagnostics r))
  ok <- run "inRange"
  unless (safe ok) $ reject ok "inRange did not complete"
  -- The JVM's default temp directory can differ from TMPDIR. TLC reports
  -- the paths of the standard modules it extracts from the jar.
  let parsed = filter ("Parsing file " `BS.isPrefixOf`) (BS.lines (diagnostics ok))
      prefix = "Parsing file " <> encodeUtf8 (T.pack (modelWorkspace model)) <> "/"
  unless (any ("/Integers.tla " `BS.isInfixOf`) parsed && all (prefix `BS.isPrefixOf`) parsed) $
    reject ok "expected TLC modules inside this workspace"
  when (any safe [ok {coverage = Nothing}, ok {coverage = Just (Coverage 4 3 1)},
                  ok {exitCode = ExitFailure 3}, ok {diagnostics = ""}]) $
    fail "accepted incomplete safety evidence"
  bad <- run "belowTwo"
  either (reject bad) pure (witness bad)
  -- Mutate one piece of otherwise valid evidence at a time.
  let refuse label r = case witness r of
        Left _ -> pure ()
        Right () -> fail ("accepted " ++ label)
  refuse "unrelated exit" bad {exitCode = ExitFailure 3}
  refuse "wrong invariant" bad {diagnostics = "Error: Invariant other is violated.\nError: The behavior up to this point is:\n"}
  unless (witness bad {traceJSON = Nothing} == Left "missing trace") $
    fail "expected an explicit rejection of missing exit-12 evidence"
  refuse "malformed trace" bad {traceJSON = Just "{"}
  let assignment = object ["name" .= (":=" :: String),
                           "location" .= object ["module" .= ("Beacon" :: String)]]
      steps = zipWith (\a b -> (a, assignment, b)) path (drop 1 path)
      sample values actions = bad {traceJSON = Just . BL.toStrict . encode $ object
        ["vars" .= ["level" :: String], "counterexample" .= object
          ["state" .= values, "action" .= actions]]}
  either (reject bad) pure (witness (sample path steps))
  refuse "wrong states" (sample (reverse path) steps)
  refuse "missing transition" (sample path (take 1 steps))
  refuse "contradictory transitions" (sample path (reverse steps))
  unknown <- run "notDeclared"
  unless (exitCode unknown == ExitFailure 151 && traceJSON unknown == Nothing &&
          "Error: The invariant notDeclared specified in the configuration file\nis not defined in the specification."
          `BS.isInfixOf` diagnostics unknown) $ reject unknown "expected an unknown invariant"
  refuse "unknown invariant" unknown

type Session = (String, FilePath)

-- Neither callback can finish until both compiled models are live. If one
-- compiler fails, concurrently cancels and joins its peer at the barrier.
session :: MVar Session -> MVar Session -> IO Session
session mine peer = withCompiledModel "Beacon.qnt" $ \model -> do
  let endpoint = compilerEndpoint model
      work = modelWorkspace model
  live <- doesDirectoryExist work
  unless live $ fail "missing model workspace"
  putMVar mine (endpoint, work)
  (otherEndpoint, otherWork) <- takeMVar peer
  when (endpoint == otherEndpoint || work == otherWork) $ fail "shared compiler endpoint or workspace"
  verify model
  pure (endpoint, work)

pair :: IO ()
pair = do
  left <- newEmptyMVar
  right <- newEmptyMVar
  (a, b) <- concurrently (session left right) (session right left)
  let checkCleanup (endpoint, work) = do
        exists <- doesPathExist work
        when exists $ fail ("workspace survived: " ++ work)
        putStrLn ("PASS " ++ endpoint ++ " cleaned " ++ work)
  mapM_ checkCleanup [a, b]
  putStrLn "PASS both sessions: 3 distinct, 0 queued, belowTwo exit 12 [0,1,2], unknown invariant and refusal controls"
  putStrLn "PASS missing trace rejected for exit 12 in both sessions"

main :: IO ()
main = do
  start <- getMonotonicTimeNSec
  result <- timeout (540 * 1000000) pair
  end <- getMonotonicTimeNSec
  case result of
    Nothing -> fail "concurrent Quint checks timed out"
    Just () -> putStrLn ("Pair elapsed " ++ show ((end - start) `div` 1000000) ++ " ms")
