#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'
here=$(cd -P -- "$(dirname "$0")" && pwd)
capture=$PLAN_DIAGRAMS_CAPTURE_DIR

# Both native builds run before collecting the Hekate fixture evidence.
case $1 in
  stack) env -u STACK_YAML -u GHC_PACKAGE_PATH -u GHC_ENVIRONMENT stack --system-ghc --no-install-ghc --lock-file error-on-write build ;;
  cabal) env -u GHC_PACKAGE_PATH -u GHC_ENVIRONMENT cabal --config-file="$PWD/cabal.config" build --offline all
         cp dist-newstyle/cache/plan.json "$capture/probe-plan.json" ;;
  *) exit 2 ;;
esac
cp "$here/../plan-diagrams/default.json" "$capture/hekate-plan.json"
for date in nov jul; do
  cp "$here/../sequence-diagrams/display-$date.json" "$capture/"
done
jq '.outcome = "skipped" | .tracks = []' "$capture/display-nov.json" > "$capture/display-skip.json"
unit=$(jq -er '."install-plan"[] | select(."pkg-name" == "hekate-shared" and ."component-name" == "lib") | .id' "$capture/hekate-plan.json")
plugin=Verification.GHC.ImportEvidence
mkdir "$capture/imports" "$capture/objects"
fixture="$here/../module-diagrams/fixture"
ghc --make -fno-code -fforce-recomp -i"$fixture" -outputdir "$capture/objects" \
  -this-unit-id "$unit" -package module-import-evidence -package aeson -package bytestring \
  -package deepseq -package scientific -package text -fplugin="$plugin" \
  "-fplugin-opt=$plugin:$capture/imports" "-fplugin-opt=$plugin:hekate-cabal-default" \
  "-fplugin-opt=$plugin:$2" "$fixture/Hekate/Shared.hs"
printf '%s\n' Hekate.Clock Hekate.Contract Hekate.Definition Hekate.Shared Hekate.Wire > "$capture/modules"
