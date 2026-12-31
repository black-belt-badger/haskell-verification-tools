{-# LANGUAGE OverloadedStrings #-}

module KubernetesDeployment (KubernetesScope(..), Identity(..), Container(..),
                             kubernetesDeployment, workloadContainers, relativeSource) where

import C4 (c4Include, imageReference, macro, quoted, relationship)
import Control.Monad (unless)
import Data.Aeson (FromJSON(..), ToJSON(..), Value(..), object, withObject, (.:), (.:?), (.!=), (.=))
import qualified Data.Aeson.Key as K
import Data.Aeson.Types (Parser, parseEither)
import qualified Data.ByteString as B
import Data.Char (isAscii, isAsciiLower, isAlphaNum)
import qualified Data.Map.Strict as M
import qualified Data.Set as S
import SequenceSyntax (token)
import System.FilePath (isRelative, splitDirectories)
import System.IO (IOMode(ReadMode), withBinaryFile)
import System.IO.Error (catchIOError)
import Verification.Cabal.JSON (uniqueJSON)

data KubernetesScope = KubernetesScope String String [FilePath] deriving Eq
data Capture = Capture Int String KubernetesScope [Value]
data Identity = Identity String String String deriving (Eq, Ord)
type Labels = M.Map String String
data Resource
  = Service Identity String Labels
  | PodTarget Identity [String] Labels (Maybe Int) [Container]
  | Unsupported
data Container = Container String String (Maybe String)

instance FromJSON Capture where
  parseJSON = withObject "Kubernetes capture" $ \o -> do
    resources <- o .: "resources" >>= withObject "rendered Kubernetes list" (\list -> do
      api <- list .: "apiVersion"
      kind <- list .: "kind"
      unless (api == ("v1" :: String) && kind == ("List" :: String)) (fail "Expected a v1 List")
      list .: "items")
    Capture <$> o .: "schema" <*> o .: "checkoutRevision" <*>
      (KubernetesScope <$> o .: "configuration" <*> o .: "defaultNamespace" <*> o .: "files") <*> pure resources

instance ToJSON Identity where
  toJSON (Identity kind namespace name) =
    object ["kind" .= kind, "namespace" .= namespace, "name" .= name]

instance ToJSON Container where
  toJSON (Container name role image) = object ["name" .= name, "role" .= role, "image" .= image]

parseResource :: String -> Value -> Parser Resource
parseResource fallback = withObject "rendered Kubernetes resource" $ \o -> do
  api <- o .: "apiVersion" :: Parser String
  kind <- o .: "kind" :: Parser String
  let identity = o .: "metadata" >>= withObject "resource metadata" (\meta -> do
        namespace <- meta .:? "namespace" .!= fallback
        name <- meta .: "name"
        unless (dnsLabel namespace && dnsName name) (fail "Invalid Kubernetes identity")
        pure (Identity kind namespace name))
      podTemplate path replicas = do
        template <- atPath path (Object o)
        withObject "pod template" (\pod -> do
          labels <- pod .:? "metadata" >>= maybe (pure M.empty)
            (withObject "pod labels" (\meta -> meta .:? "labels" .!= M.empty))
          containers <- pod .: "spec" >>= parseContainers
          unless (validLabels labels) (fail "Invalid pod labels")
          PodTarget <$> identity <*> pure path <*> pure labels <*> pure replicas <*> pure containers) template
      atPath path value = foldl (\parent key -> parent >>= withObject "pod template path" (.: K.fromString key))
                                (pure value) path
      workload path scaled = do
        spec <- o .: "spec"
        replicas <- if scaled then withObject "replicas" (.:? "replicas") spec else pure Nothing
        unless (maybe True (>= 0) replicas) (fail "Invalid replica count")
        podTemplate path replicas
  case (api,kind) of
    ("v1","Service") -> do
      (serviceType, selectors) <- o .: "spec" >>= withObject "service spec" (\spec ->
        (,) <$> (spec .:? "type" .!= "ClusterIP") <*> (spec .:? "selector" .!= M.empty))
      unless (elem serviceType ["ClusterIP","NodePort","LoadBalancer","ExternalName"] && validLabels selectors)
        (fail "Invalid Service type or selector")
      Service <$> identity <*> pure serviceType <*> pure selectors
    ("v1","Pod") -> do
      ident <- identity
      labels <- o .: "metadata" >>= withObject "pod labels" (\meta -> meta .:? "labels" .!= M.empty)
      unless (validLabels labels) (fail "Invalid pod labels")
      PodTarget ident [] labels Nothing <$> (o .: "spec" >>= parseContainers)
    ("apps/v1", _) | elem kind ["Deployment","ReplicaSet","StatefulSet","DaemonSet"] ->
      workload ["spec","template"] (kind /= "DaemonSet")
    ("batch/v1","Job") -> workload ["spec","template"] False
    ("batch/v1","CronJob") -> workload ["spec","jobTemplate","spec","template"] False
    _ -> pure Unsupported

parseContainers :: Value -> Parser [Container]
parseContainers = withObject "pod spec" $ \o -> do
  regular <- o .: "containers" >>= traverse (parseContainer False)
  initial <- (o .:? "initContainers" .!= []) >>= traverse (parseContainer True)
  let names = [name | Container name _ _ <- regular ++ initial]
  unless (not (null regular) && length names == S.size (S.fromList names))
    (fail "Expected distinct pod containers")
  pure (sortContainers (regular ++ initial))
  where
    sortContainers = M.elems . M.fromList . map (\c@(Container name _ _) -> (name,c))
    parseContainer isInit = withObject "declared pod container" $ \o -> do
      name <- o .: "name"
      image <- o .:? "image"
      restart <- o .:? "restartPolicy" :: Parser (Maybe String)
      unless (dnsLabel name && maybe True imageReference image) (fail "Invalid container or image identifier")
      let role
            | not isInit = "regular"
            | restart == Just "Always" = "sidecar"
            | otherwise = "init"
      pure (Container name role image)

readResources :: FilePath -> String -> KubernetesScope -> IO [Resource]
readResources path revision expected@(KubernetesScope config fallback files) = do
  bytes <- withBinaryFile path ReadMode (\handle -> B.hGet handle (2 * 1024 * 1024 + 1))
    `catchIOError` \_ -> fail "Cannot read required Kubernetes capture"
  unless (B.length bytes <= 2 * 1024 * 1024) (fail "Kubernetes capture exceeds 2 MiB")
  Capture schema captured scope items <-
    either (const (fail "Invalid rendered Kubernetes capture")) pure (uniqueJSON bytes >>= parseEither parseJSON)
  unless (schema == 1 && captured == revision && scope == expected && token config && dnsLabel fallback &&
          not (null files) && all relativeSource files)
    (fail "Kubernetes capture does not match the requested checkout, files or namespace")
  resources <- either (const (fail "Invalid Kubernetes resource, label or pod template")) pure
    (traverse (parseEither (parseResource fallback)) items)
  let identities = [key | Service key _ _ <- resources] ++ [key | PodTarget key _ _ _ _ <- resources]
  unless (length identities == S.size (S.fromList identities)) (fail "Duplicate Kubernetes resource identity")
  pure resources

workloadContainers :: FilePath -> String -> KubernetesScope -> IO [(Identity, [String], Container)]
workloadContainers path revision scope = do
  resources <- readResources path revision scope
  pure [(workload, location, container) |
         PodTarget workload location _ _ containers <- resources, container <- containers]

kubernetesDeployment :: FilePath -> String -> KubernetesScope -> IO (Value, Maybe String)
kubernetesDeployment path revision scope@(KubernetesScope config fallback files) = do
  resources <- readResources path revision scope
  let services = [(key,serviceType,selector) | Service key serviceType selector <- resources]
      pods = [(key,pathToPod,labels,replicas,containers) | PodTarget key pathToPod labels replicas containers <- resources]
      keys = [key | (key,_,_) <- services] ++ [key | (key,_,_,_,_) <- pods]
      aliases = M.fromList (zip (S.toAscList (S.fromList keys)) ["c" ++ show n | n <- [1 :: Int ..]])
      alias key = aliases M.! key
      serviceMap = M.fromList [(key,(serviceType,selector)) | (key,serviceType,selector) <- services]
      podMap = M.fromList [(key,(location,labels,replicas,containers)) | (key,location,labels,replicas,containers) <- pods]
      matches (Identity _ namespace _) selector (Identity _ other _, (_, labels, _, _)) =
        namespace == other && M.isSubmapOf selector labels
      selection key (serviceType,selector)
        | serviceType == "ExternalName" = ([], ["external-name"])
        | M.null selector = ([], ["no-selector"])
        | null targets = ([], ["no-matching-pod-labels"])
        | otherwise = (targets, [])
        where targets = [target | (target,_) <- filter (matches key selector) (M.toAscList podMap)]
      selected = M.mapWithKey selection serviceMap
      edges = [(key,target) | (key,(targets,_)) <- M.toAscList selected, target <- targets]
      selectorEvidence (key,(serviceType,selector)) = object
        ["id" .= key, "alias" .= alias key, "type" .= serviceType, "selector" .= selector,
         "source" .= ["spec","selector" :: String]]
      podEvidence (key,(location,_,replicas,containers)) = object
        ["workload" .= key, "alias" .= alias key, "podPath" .= location,
         "declaredReplicas" .= replicas, "containers" .= containers]
      edgeEvidence (key,target) = object
        ["from" .= key, "to" .= target, "kind" .= ("declared-routing-selection" :: String),
         "servicePath" .= ["spec","selector" :: String],
         "targetPath" .= (podLocation target ++ ["metadata","labels"])]
      podLocation key = let (location,_,_,_) = podMap M.! key in location
      skipped = length [() | Unsupported <- resources]
      omissions :: [Value]
      omissions =
        [object ["service" .= key, "reason" .= (reason :: String)] |
          (key,(_,reasons)) <- M.toAscList selected, reason <- reasons] ++
        [object ["reason" .= ("unsupported-resources" :: String), "count" .= skipped] | skipped > 0] ++
        [object ["reason" .= ("no-supported-resources" :: String)] | null keys]
      evidence = object ["schema" .= (1 :: Int), "kind" .= ("c4-kubernetes" :: String),
        "scope" .= ("declared-deployment" :: String), "configuration" .= config, "defaultNamespace" .= fallback,
        "checkoutRevision" .= revision, "files" .= files, "services" .= map selectorEvidence (M.toAscList serviceMap),
        "podTargets" .= map podEvidence (M.toAscList podMap), "relationships" .= map edgeEvidence edges,
        "omissions" .= omissions]
      node key@(Identity kind namespace name) = macro "Deployment_Node"
        [alias key, quoted (namespace ++ "/" ++ name), quoted (case kind of
          "Service" -> "Kubernetes Service"
          "Pod" -> "Kubernetes Pod"
          _ -> kind ++ " pod template")]
      line (from,to) = relationship (alias from) (alias to) "Selects pod labels" "Declared routing"
      diagram = unlines (["@startuml",c4Include "c4-kubernetes","title Kubernetes / " ++ config] ++
                 map node (M.keys aliases) ++ map line edges ++ ["@enduml"])
  pure (evidence, if null keys then Nothing else Just diagram)

relativeSource :: FilePath -> Bool
relativeSource path = not (null path) && isRelative path &&
  all (\part -> token part && part /= "." && part /= "..") (splitDirectories path)

dnsLabel :: String -> Bool
dnsLabel = framed 63 (\c -> isAsciiLower c || asciiDigit c) (== '-')

dnsName :: String -> Bool
dnsName name = length name <= 253 && parts name
  where
    valid = framed 253 (\c -> isAsciiLower c || asciiDigit c) (== '-')
    parts value = case break (== '.') value of
      (label, []) -> valid label
      (label, _:rest) -> valid label && parts rest

asciiDigit :: Char -> Bool
asciiDigit c = c >= '0' && c <= '9'

framed :: Int -> (Char -> Bool) -> (Char -> Bool) -> String -> Bool
framed limit alnum punctuation word = case word of
  [] -> False
  first:_ -> length word <= limit && alnum first && alnum (last word) && all (\c -> alnum c || punctuation c) word

validLabels :: Labels -> Bool
validLabels = all (\(key,value) -> labelKey key && (null value || labelPart value)) . M.toList
  where
    labelKey key = case break (== '/') key of
      (part,[]) -> labelPart part
      (prefix,'/':part) -> dnsName prefix && labelPart part
      _ -> False
    labelPart = framed 63 (\c -> isAscii c && isAlphaNum c) (\c -> elem c ("-._" :: String))
