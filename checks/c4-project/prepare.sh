#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'
tool=$1
assets=$2
output=$3
here=$(cd -P -- "$(dirname "$0")" && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"

"$here/../diagram-composition/prepare.sh" "$tool" "$assets" "$output"
new_hekate=dddddddddddddddddddddddddddddddddddddddd
mkdir hekate-next
jq -n --arg rev "$new_hekate" '{schema:1,sourceRevision:$rev,views:
  (["client","shared"] | map({name:.,kind:"dependencies",plan:"plan.json",
    package:("hekate-"+.),component:"lib",configuration:"hekate-cabal-default"}))}' > library.json
"$tool" build --write hekate-next "$PWD/library.json" "$new_hekate" "$assets" -- \
  bash -c 'cp "$1" "$PLAN_DIAGRAMS_CAPTURE_DIR/plan.json"' capture "$here/../plan-diagrams/default.json"
mv hekate-next/derived/repo/diagrams "$output/hekate-next"

run() {
  local scenario=$1 snapshot=$2 protocol=$3 outcome=$4
  local revision digest
  revision=$(jq -er .sourceRevision "$output/$snapshot/index.json")
  digest=$(jq -er '.views[0].evidenceSha256' "$output/$snapshot/index.json")
  mkdir "$scenario"
  jq -n --arg rev "$revision" --arg run "$scenario" '{schema:1,sourceRevision:$rev,
    views:[{name:"runtime",kind:"c4-dynamic",transcript:"run.json",track:"relay",run:$run}]}' > runtime.json
  jq --arg rev "$revision" --arg run "$scenario" --arg build "$digest" --arg outcome "$outcome" '
    .revision=$rev | .run=$run | .scenario=$run | .buildEvidenceSha256=$build | .outcome=$outcome |
    if $outcome=="skipped" then .tracks=[]
    else .tracks += [
      {id:"buyer-wait",events:[{ref:"wait/buyer",kind:"exit",from:"buyer"}]},
      {id:"seller-wait",events:[{ref:"wait/seller",kind:"exit",from:"seller"}]}] end
  ' "$here/../sequence-diagrams/display-$protocol.json" > transcript.json
  "$tool" build --write "$scenario" "$PWD/runtime.json" "$revision" "$assets" -- \
    bash -c 'cp "$1" "$PLAN_DIAGRAMS_CAPTURE_DIR/run.json"' capture "$PWD/transcript.json"
  mv "$scenario/derived/repo/diagrams" "$output/$scenario"
}
run cli-run cli nov passed
run tui-run tui jul passed
run tui-next-run tui-next jul passed
run cli-skipped cli nov skipped
