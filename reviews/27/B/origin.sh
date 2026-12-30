#!/bin/bash
set -euo pipefail
export TMPDIR="$PWD/buildtmp"
mkdir -p "$TMPDIR" obj
timeout 20 ghc -v0 -threaded -package aeson -package cryptohash-sha256 -i"$repo/cabal-origin/src" -i"$repo/archive-inventory/src" -outputdir origin-obj -o origin Origin.hs
timeout 5 ./origin
