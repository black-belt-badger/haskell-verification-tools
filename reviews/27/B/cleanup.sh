#!/bin/bash
set -eu
mkdir -p buildtmp
TMPDIR="$PWD/buildtmp" timeout 10s runghc Cleanup.hs
