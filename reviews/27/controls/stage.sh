#!/usr/bin/env bash
# Run in a fresh directory with the pinned Stack environment.
set -euo pipefail
mkdir tmp bin cache
cp "$repo/checks/quint-consumer/Beacon.qnt" .
timeout -k 2s 50s ghc -v0 -threaded -package async -package aeson -package quint-tlc \
  -outputdir . -o pair "$repo/checks/quint-consumer/Main.hs"
export CONTROL="$PWD" TMPDIR="$PWD/tmp" QUINT_TOOLS_DIR="$PWD/cache"
printf '#!/bin/sh\necho "openjdk 21"\n' > bin/java
cat > bin/curl <<'SH'
#!/bin/bash
set -eu
while [[ $1 != -o ]]; do shift; done
printf 'partial' > "$2"
if mkdir "$CONTROL/first" 2>/dev/null; then
  (sleep 2; touch "$CONTROL/survived") &
  echo "$PWD" > "$CONTROL/stalled"
  wait
else
  for i in {1..100}; do test -s "$CONTROL/stalled" && break; sleep .01; done
  echo "$PWD" > "$CONTROL/failed"
  echo 'deliberate download failure' >&2
  exit 43
fi
SH
chmod +x bin/*
status=0
PATH="$PWD/bin:$PATH" timeout -k 2s 9s ./pair >out 2>err || status=$?
test "$status" = 1
test ! -s out
grep -F 'deliberate download failure' err
grep -F 'ExitFailure 43' err
test -s stalled && test -s failed || exit 1
if cmp -s stalled failed; then exit 1; fi
sleep 2.2
test ! -e survived
test -z "$(ls -A tmp)"
test -z "$(ls -A cache)"
echo "PASS two distinct sessions, first failure retained, no surviving marker or staged asset"
