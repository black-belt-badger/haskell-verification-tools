module Coverage (checkCoverage) where

import Control.Monad (unless)
import qualified Data.Set as Set
import Distribution.Compiler (AbiTag(NoAbiTag), unknownCompilerInfo)
import Distribution.PackageDescription hiding (options)
import Distribution.PackageDescription.Configuration (finalizePD)
import Distribution.Simple.PackageDescription (readGenericPackageDescription)
import Distribution.Parsec (Parsec, simpleParsec)
import Distribution.Pretty (prettyShow)
import Distribution.Types.ComponentRequestedSpec (ComponentRequestedSpec(OneComponentRequestedSpec))
import Distribution.Verbosity (silent)
import System.Directory (doesFileExist)
import System.FilePath ((</>))

data Options = Options [(FlagName, Bool)] [String] (Maybe FilePath)

options :: Options -> [String] -> IO Options
options current [] = pure current
options (Options flags excluded pages) ("--flag":assignment:rest) = do
  let (name, value) = break (== '=') assignment
  flag <- parse "flag name" name
  enabled <- case value of
    "=true" -> pure True
    "=false" -> pure False
    _ -> fail "Expected --flag NAME=true or NAME=false"
  ensure (flag `notElem` map fst flags) ("Duplicate flag " ++ name)
  options (Options ((flag, enabled):flags) excluded pages) rest
options (Options flags excluded pages) ("--exclude":name:rest) =
  options (Options flags (name:excluded) pages) rest
options (Options flags excluded Nothing) ("--generated":directory:rest) =
  options (Options flags excluded (Just directory)) rest
options _ _ = fail "Expected --flag NAME=BOOL, --exclude MODULE or --generated DIRECTORY"

parse :: Parsec a => String -> String -> IO a
parse label value = maybe (fail ("Invalid " ++ label ++ " " ++ value)) pure (simpleParsec value)

ensure :: Bool -> String -> IO ()
ensure ok message = unless ok (fail message)

checkCoverage :: (String -> IO [String]) -> FilePath -> String -> String -> String -> String -> [String] -> IO ()
checkCoverage modulesFor descriptor component revision target compiler arguments = do
  generic <- readGenericPackageDescription silent descriptor
  selected <- parse "component" component
  libraryName <- case selected of
    CLibName name -> pure name
    _ -> fail "Expected a library component"
  platform <- parse "platform" target
  compilerId <- parse "compiler" compiler
  Options flags excluded pages <- options (Options [] [] Nothing) arguments
  let identifier = package (packageDescription generic)
      label = prettyShow identifier ++ " " ++ component ++ " at " ++ revision
              ++ " (" ++ target ++ ", " ++ compiler ++ ")"
      declaredFlags = Set.fromList (map flagName (genPackageFlags generic))
      suppliedFlags = Set.fromList (map fst flags)
      names = Set.fromList
      difference left right = Set.toAscList (left `Set.difference` right)
  ensure (declaredFlags == suppliedFlags) $
    label ++ ": flag assignment differs. Missing " ++ show (map prettyShow (difference declaredFlags suppliedFlags))
          ++ ", unknown " ++ show (map prettyShow (difference suppliedFlags declaredFlags))
  -- The caller supplies the solved flags. Resolve descriptor conditionals
  -- without performing dependency resolution or choosing alternate flags.
  resolved <- case finalizePD (mkFlagAssignment flags) (OneComponentRequestedSpec selected)
                     (const True) platform (unknownCompilerInfo compilerId NoAbiTag) [] generic of
    Right (configured, _) -> pure configured
    Left _ -> fail (label ++ ": cannot resolve descriptor")
  lib <- case filter ((== libraryName) . libName) (maybe [] pure (library resolved) ++ subLibraries resolved) of
    [entry] -> pure entry
    _ -> fail (label ++ ": library component absent")
  ensure (libVisibility lib == LibraryVisibilityPublic && buildable (libBuildInfo lib)) $
    label ++ ": component must be a buildable public library"
  policy <- modulesFor (prettyShow (pkgName identifier))
  let local = names (map prettyShow (exposedModules lib))
      exported = local <> names (map (prettyShow . moduleReexportName) (reexportedModules lib))
      ignored = names excluded
      required = exported `Set.difference` ignored
      actual = names policy
  ensure (length policy == Set.size actual) (label ++ ": duplicate policy module")
  ensure (length excluded == Set.size ignored && Set.null (ignored `Set.difference` exported))
    (label ++ ": exclusions must name distinct exposed modules")
  ensure (required == actual) $
    label ++ ": module policy mismatch. Missing " ++ show (difference required actual)
          ++ ", unexpected " ++ show (difference actual required)
  case pages of
    Nothing -> pure ()
    Just directory -> do
      missing <- traverse (\name -> do
        let path = "src" </> name ++ ".html"
        exists <- doesFileExist (directory </> path)
        pure [path | not exists]) (Set.toAscList (local `Set.intersection` required))
      ensure (all null missing) (label ++ ": missing generated source pages " ++ show (concat missing))
  putStrLn ("PASS " ++ label ++ " covers " ++ show (Set.size required) ++ " public modules")
