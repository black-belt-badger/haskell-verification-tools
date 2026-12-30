#!/bin/bash
set -euo pipefail
export TMPDIR="$PWD/buildtmp"
mkdir -p "$TMPDIR" obj
unset FAIL_SIGNAL_TEST
timeout 8s gcc short-peer.c -o short-peer
timeout 30s ghc -v0 -threaded -package async -package temporary -i"$repo/quint-tlc/src" -i"$repo/interactive-process/src" -outputdir challenge-obj -o challenge Discriminate.hs Fault.c -optl-Wl,--wrap=killpg
timeout -k 2 17 ./challenge
