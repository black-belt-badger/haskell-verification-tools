#!/usr/bin/env bash
# Optional real-tool control. Never write into the user's cache.
set -euo pipefail
mkdir cached-run; cp Cached.hs cached-run/; cd cached-run; mkdir tmp cache
cp "$repo/checks/quint-consumer/Beacon.qnt" .
cp "$REVIEW_ASSETS"/{apalache.tgz,quint-linux-amd64} cache/
export QUINT_TOOLS_DIR="$PWD/cache" TMPDIR="$PWD/tmp"
sha256sum cache/*
timeout -k 2s 50s ghc -v0 -threaded -package quint-tlc -outputdir . -o cached Cached.hs
for mode in healthy lock lockfail; do
  timeout -k 3s 55s ./cached "$mode"
  chmod 700 tmp
  mv tmp "$mode-after"
  mkdir tmp
done
