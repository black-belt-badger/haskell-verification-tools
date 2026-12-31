{-# LANGUAGE OverloadedStrings #-}

module ImageJoins (imageJoins) where

import C4 (c4Include, macro, quoted, relationship)
import Control.Monad (unless)
import Data.Aeson (FromJSON(..), Value, object, withObject, (.:), (.=))
import Data.Aeson.Types (parseEither)
import qualified Data.ByteString as B
import Data.Char (isHexDigit, toLower)
import Data.List (intercalate, sortOn, stripPrefix)
import qualified Data.Map.Strict as M
import qualified Data.Set as S
import KubernetesDeployment (Container(..), Identity(..), KubernetesScope(..), relativeSource, workloadContainers)
import SequenceSyntax (token)
import System.IO (IOMode(ReadMode), withBinaryFile)
import System.IO.Error (catchIOError)
import Verification.Cabal.JSON (uniqueJSON)

data Receipts = Receipts Int String String [Artifact]
data Artifact = Artifact String FilePath String
data Declared = Declared Identity [String] String String
data Omission = MissingDigest | UnmatchedDigest | AmbiguousDigest Int

instance FromJSON Receipts where
  parseJSON = withObject "image build receipts" $ \o ->
    Receipts <$> o .: "schema" <*> o .: "checkoutRevision" <*> o .: "configuration" <*> o .: "artifacts"

instance FromJSON Artifact where
  parseJSON = withObject "image artifact receipt" $ \o -> do
    ident <- o .: "id"
    receipt <- o .: "receipt"
    digest <- o .: "metadata" >>= withObject "Buildx metadata" (.: "containerimage.digest")
    unless (token ident && notElem '/' ident && relativeSource receipt) (fail "Invalid artifact identity")
    maybe (fail "Invalid Buildx image digest") (pure . Artifact ident receipt) (sha256Digest digest)

sha256Digest :: String -> Maybe String
sha256Digest digest = do
  hex <- stripPrefix "sha256:" digest
  if length hex == 64 && all isHexDigit hex then Just ("sha256:" ++ map toLower hex) else Nothing

imageDigest :: String -> Maybe String
imageDigest ref = case break (== '@') ref of
  (_,'@':digest) -> sha256Digest digest
  _ -> Nothing

imageJoins :: FilePath -> FilePath -> String -> KubernetesScope -> String -> IO (Value, Maybe String)
imageJoins capture receipt revision scope@(KubernetesScope deployConfig namespace files) buildConfig = do
  containers <- workloadContainers capture revision scope
  bytes <- withBinaryFile receipt ReadMode (\handle -> B.hGet handle (2 * 1024 * 1024 + 1))
    `catchIOError` \_ -> fail "Cannot read required image build receipts"
  unless (B.length bytes <= 2 * 1024 * 1024) (fail "Image build receipts exceed 2 MiB")
  Receipts schema captured capturedConfig artifacts <- either (const (fail "Invalid image build receipts")) pure
    (uniqueJSON bytes >>= parseEither parseJSON)
  unless (schema == 1 && captured == revision && capturedConfig == buildConfig && token buildConfig)
    (fail "Image build receipts do not match the requested checkout or build configuration")
  let ids = S.fromList [ident | Artifact ident _ _ <- artifacts]
      paths = S.fromList [path | Artifact _ path _ <- artifacts]
  unless (S.size ids == length artifacts && S.size paths == length artifacts)
    (fail "Duplicate image artifact ID or receipt")
  let byDigest = M.fromListWith (++) [(digest,[artifact]) | artifact@(Artifact _ _ digest) <- artifacts]
      ordered = sortOn (\(workload,_,Container name _ _) -> (workload,name)) containers
      declarations =
        [(Declared workload location name role, image >>= imageDigest) |
          (workload,location,Container name role image) <- ordered]
      resolve Nothing = Left MissingDigest
      resolve (Just digest) = case M.findWithDefault [] digest byDigest of
        [] -> Left UnmatchedDigest
        [artifact] -> Right artifact
        candidates -> Left (AmbiguousDigest (length candidates))
      results = [(declared,resolve digest) | (declared,digest) <- declarations]
      bindings = [(declared,artifact) | (declared,Right artifact) <- results]
      declare (Declared workload location name role) = object
        ["workload" .= workload, "container" .= name, "role" .= role,
         "source" .= (location ++ ["spec", if role == "regular" then "containers" else "initContainers",name,"image"])]
      built (Artifact ident from digest) = object
        ["id" .= ident, "receipt" .= from, "field" .= ("containerimage.digest" :: String), "digest" .= digest]
      binding (declared,artifact) = object
        ["kind" .= ("declared-image-artifact" :: String), "declaration" .= declare declared, "build" .= built artifact]
      missing (declared,reason) = object (["declaration" .= declare declared, "reason" .= tag reason] ++
        ["candidateCount" .= count | AmbiguousDigest count <- [reason]])
      tag MissingDigest = "no-pinned-image-digest" :: String
      tag UnmatchedDigest = "no-matching-image-artifact"
      tag (AmbiguousDigest _) = "ambiguous-image-artifact"
      omissions = map missing [(declared,reason) | (declared,Left reason) <- results] ++
        [object ["reason" .= ("no-declared-containers" :: String)] | null declarations]
      evidence = object ["schema" .= (1 :: Int), "kind" .= ("c4-image-joins" :: String),
        "scope" .= ("declared-build-binding" :: String), "checkoutRevision" .= revision,
        "deploymentConfiguration" .= deployConfig, "defaultNamespace" .= namespace,
        "deploymentFiles" .= files, "buildConfiguration" .= buildConfig,
        "relationships" .= map binding bindings, "omissions" .= omissions]
      artifactNames = S.toAscList (S.fromList [ident | (_,Artifact ident _ _) <- bindings])
      aliases = M.fromAscList (zip artifactNames ["c" ++ show n | n <- [1 + length bindings ..]])
      numbered = zip ["c" ++ show n | n <- [1 :: Int ..]] bindings
      node ident name role = macro "Deployment_Node" [ident,quoted name,quoted role]
      containerLabel (Declared (Identity kind ns name) _ container _) = intercalate "/" [ns,kind,name,container]
      diagram = unlines (["@startuml",c4Include "c4-image-joins","title Kubernetes / " ++ deployConfig] ++
        [node ident (containerLabel declared) "Kubernetes container" | (ident,(declared,_)) <- numbered] ++
        [node alias ident "Built OCI image" | (ident,alias) <- M.toAscList aliases] ++
        [relationship ident (aliases M.! artifact) "Image digest matches" "Declared build binding" |
          (ident,(_,Artifact artifact _ _)) <- numbered] ++ ["@enduml"])
  pure (evidence, if null bindings then Nothing else Just diagram)
