#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'
cd -P -- "${1:?pass an existing scratch directory}"

fetch() {
  local url=$1 file=$2 digest=$3
  curl -fsSL --max-time 30 "$url" -o "$file"
  printf '%s  %s\n' "$digest" "$file" | sha256sum --check
}
fetch https://hackage.haskell.org/package/sec-edgar-api-0.1.3.0/sec-edgar-api-0.1.3.0.tar.gz api.tar.gz \
  9172111b064d5c3c762634e81c3ddc06e2256e19f08bc7ac5cfc6b5515eb9a82
fetch https://hackage.haskell.org/package/sec-edgar-client-0.1.3.0/sec-edgar-client-0.1.3.0.tar.gz client.tar.gz \
  91575975116c94880572a82ab9cc03131cf081ea0981c133db71397dc0624ea5
fetch https://hackage.haskell.org/package/ollama-api-0.1.3.0/ollama-api-0.1.3.0.tar.gz ollama.tar.gz \
  82e4d4c321d8182dc9939a942cbc789d85537b2bc19a8bd97284ede10ac62ac4
fetch https://raw.githubusercontent.com/black-belt-badger/sec-edgar-client/c66e53e226e8e8f0eec70466f491208ae90690a0/ci/haddock/policy.json corrected.json \
  6a111e130a0952ab15877826946a382388adc9585e43a0f84ba269dad6fbe140
tar -xOzf api.tar.gz sec-edgar-api-0.1.3.0/sec-edgar-api.cabal > api.cabal
tar -xOzf client.tar.gz sec-edgar-client-0.1.3.0/sec-edgar-client.cabal > client.cabal
tar -xOzf client.tar.gz sec-edgar-client-0.1.3.0/ci/haddock/policy.json > published.json
tar -xOzf ollama.tar.gz ollama-api-0.1.3.0/ollama-api.cabal > ollama.cabal
