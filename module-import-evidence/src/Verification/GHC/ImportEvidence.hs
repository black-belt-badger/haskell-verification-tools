{-# LANGUAGE OverloadedStrings #-}

module Verification.GHC.ImportEvidence (plugin) where

import Control.Exception (bracket, onException)
import Control.Monad (unless, when)
import Data.Aeson (Value, encode, object, (.=))
import qualified Data.ByteString.Lazy as L
import Data.List (sort, sortOn)
import GHC.Plugins
  ( Plugin(..), PluginRecompile(ForceRecompile), defaultPlugin, liftIO, moduleName, moduleNameString, moduleUnit
  , srcSpanStartLine, srcSpanStartCol, SrcSpan(..), unitString, ms_hsc_src )
import GHC.Settings.Config (cProjectVersion)
import GHC.Tc.Types (ImportAvails(imp_mods), TcGblEnv(tcg_mod, tcg_imports))
import GHC.Types.SourceFile (HscSource(HsSrcFile))
import GHC.Unit.Module.Env (moduleEnvToList)
import GHC.Unit.Module.Imported (ImportedBy(..), ImportedModsVal(imv_span))
import System.FilePath ((</>))
import System.IO (hClose)
import System.Posix.IO (OpenFileFlags(creat, exclusive), OpenMode(WriteOnly), closeFd,
                        defaultFileFlags, fdToHandle, openFd)

plugin :: Plugin
plugin = defaultPlugin {typeCheckResultAction = capture, pluginRecompile = const (pure ForceRecompile)}
  where
    capture options summary env = case options of
      [destination, configuration, revision] -> do
        when (ms_hsc_src summary == HsSrcFile) $ liftIO $ do
          let current = tcg_mod env
              name = moduleNameString (moduleName current)
              imported = sortOn fst
                [ ((unitString (moduleUnit target), moduleNameString (moduleName target)), sort (map position sites))
                | (target, sites) <- moduleEnvToList (imp_mods (tcg_imports env)) ]
              payload = object
                [ "schema" .= (1 :: Int), "compiler" .= ("ghc-" ++ cProjectVersion)
                , "configuration" .= configuration, "checkoutRevision" .= revision
                , "unit" .= unitString (moduleUnit current), "module" .= name
                , "imports" .= [object ["unit" .= u, "module" .= m, "sites" .= map site places]
                                | ((u,m), places) <- imported] ]
          unless (all (`notElem` ("/\\" :: String)) name) (fail "Invalid module name for capture path")
          let path = destination </> name ++ ".json"
              acquire = do
                fd <- openFd path WriteOnly defaultFileFlags {exclusive = True, creat = Just 0o600}
                fdToHandle fd `onException` closeFd fd
          bracket acquire hClose $ \handle -> L.hPut handle (encode payload <> "\n")
        pure env
      _ -> fail "ImportEvidence expects three plugin options: OUTPUT_DIR, CONFIGURATION, CHECKOUT_SHA"

position :: ImportedBy -> Maybe (Int, Int)
position (ImportedByUser imported) = case imv_span imported of
  RealSrcSpan span' _ -> Just (srcSpanStartLine span', srcSpanStartCol span')
  _ -> Nothing
position ImportedBySystem = Nothing

site :: Maybe (Int, Int) -> Maybe Value
site = fmap (\(line, column) -> object ["line" .= line, "column" .= column])
