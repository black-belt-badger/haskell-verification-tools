#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'
checker=$(realpath -e -- "$1")
inputs=$(realpath -e -- "$2")
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
cd "$work"
check() {
  local policy=$1 descriptor=$2 component=$3
  shift 3
  timeout -k 1s 5s "$checker" --policy "$policy" check-coverage "$descriptor" "$component" r0 x86_64-linux ghc-9.10.3 "$@"
}
refuse() {
  local reason=$1
  shift
  local status=0
  check "$@" > out 2> err || status=$?
  if [[ $status != 1 || -s out ]] || ! grep -Fq -- "$reason" err; then
    cat out err >&2
    exit 1
  fi
  echo "PASS refusal for $reason"
}
published="$inputs/published.json"
corrected="$inputs/corrected.json"
api="$inputs/api.cabal"
client="$inputs/client.cabal"

refuse 'Missing ["SEC.Edgar.Submission"], unexpected []' "$published" "$api" lib
grep -Fq 'sec-edgar-api-0.1.3.0 lib at r0' err
check "$corrected" "$api" lib
check "$corrected" "$client" lib
refuse 'component must be a buildable public library' "$corrected" "$client" lib:client-internal
jq '(.packages[] | select(.name == "sec-edgar-api") | .publicModules) += ["SEC.Edgar.Stale"]' "$corrected" > stale.json
refuse 'unexpected ["SEC.Edgar.Stale"]' stale.json "$api" lib
mkdir -p docs/src
touch docs/src/{SEC.Edgar,SEC.Edgar.Operations}.html
refuse 'missing generated source pages ["src/SEC.Edgar.Submission.html"]' "$corrected" "$api" lib --generated docs
touch docs/src/SEC.Edgar.Submission.html
check "$corrected" "$api" lib --generated docs
check "$published" "$api" lib --exclude SEC.Edgar.Submission
refuse 'exclusions must name distinct exposed modules' "$corrected" "$api" lib --exclude SEC.Edgar.Internal

# Independent expected inventory from Ollama's CheckPackage publicModules.
jq '(.packages[0] | .name = "ollama-api" | .publicModules = [
  "Ollama.Account","Ollama.BlobDigest","Ollama.Chat","Ollama.Delete","Ollama.Embed",
  "Ollama.Endpoint","Ollama.Generate","Ollama.GenerationFields","Ollama.Image",
  "Ollama.JSON","Ollama.Model","Ollama.Models","Ollama.Native","Ollama.Native.Contracts",
  "Ollama.Native.Framing","Ollama.Native.Operations","Ollama.Reply","Ollama.SystemOne",
  "Ollama.Web"]) as $api | .packages = [$api]' "$corrected" > ollama.json
check ollama.json "$inputs/ollama.cabal" lib

cat > conditional.cabal <<'CABAL'
cabal-version: 3.0
name: conditional
version: 0.1.0.0
flag extended
  default: False
  manual: True
library
  exposed-modules: Public.Base
  if flag(extended) && os(linux) && impl(ghc >= 9.10)
    exposed-modules: Public.Extended
  build-depends: base
  default-language: Haskell2010
CABAL
jq '(.packages[0] | .name = "conditional" | .publicModules = ["Public.Base"]) as $pkg | .packages = [$pkg]' "$corrected" > conditional.json
check conditional.json conditional.cabal lib --flag extended=false
refuse 'Missing ["Public.Extended"]' conditional.json conditional.cabal lib --flag extended=true
refuse 'flag assignment differs' conditional.json conditional.cabal lib
