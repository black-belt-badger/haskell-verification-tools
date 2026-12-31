#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'
tool=$(realpath -e -- "$1")
assets=$(realpath -e -- "$2")
output=${3:-}
here=$(cd -P -- "$(dirname "$0")" && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"

revision=f5d91574049de275b1016fc0dad6134c081a8ef3
nov="$here/display-nov.json"
jul="$here/display-jul.json"
project() {
  timeout -k 1s 5s "$tool" sequence "$1" "$revision" "$2" "$3"
}
for mode in display-nov display-jul; do
  project "$here/$mode.json" "hekate-package-$mode" "$mode"
  jq -e --slurpfile capture "$here/$mode.json" '
    .checkoutRevision == $capture[0].revision and .protocol == $capture[0].protocol and
    .tracks[0].events == $capture[0].tracks[0].events and
    [.participants[].id] == ["buyer","seller"]' "$mode/evidence.json" > /dev/null
done
grep -Fqx 'p1 -> p2 : request initialize #2' display-nov/sequence.puml
grep -Fqx 'p1 -> p2 : notification notifications/initialized' display-nov/sequence.puml
grep -Fqx 'p1 -> p2 : request server/discover #2' display-jul/sequence.puml
test "$(grep -Fc ': reply #' display-nov/sequence.puml)" -eq 3
test "$(grep -Fc ': reply #' display-jul/sequence.puml)" -eq 3
echo "PASS both recorded Hekate dates and the one-way legacy notification"

interleaved="$here/interleaved.json"
digest=$(sha256sum "$interleaved")
jq --arg hash "${digest%% *}" --arg sha "$revision" '
   {schema:1, revision:$sha, run:"interleaved", scenario:"concurrent-fixture",
    binding:"stdio", protocol:"fixture", outcome:"passed",
    producer:"checks/sequence-diagrams/interleaved.json", sourceSha256:$hash,
    participants:([.[].from, .[].to | select(. != null)] | unique),
    tracks:(group_by(.track) | map({id:.[0].track,events:map(del(.track))}))}
' "$interleaved" > concurrent.json
project concurrent.json interleaved concurrent
jq '.tracks |= reverse | .participants |= reverse' concurrent.json > reversed.json
project reversed.json interleaved repeated
diff -ru concurrent repeated
jq -e '[.tracks[].events | map(.kind)] == [["spawn","request","reply","exit"],["spawn","request","reply","exit"]] and
    [.tracks[].events[1].correlation] == ["4","4"] and .omissions == []' concurrent/evidence.json > /dev/null
grep -Fqx 'par left' concurrent/sequence.puml
grep -Fqx 'else right' concurrent/sequence.puml
echo "PASS interleaved arrivals retain two independent ordered exchanges with the same correlation"

refuse() {
  local expected=$1
  shift
  local code=0
  project "$@" > out 2> err || code=$?
  test "$code" -eq 1
  grep -Fq -- "$expected" err || { cat err >&2; exit 1; }
  test ! -e "${!#}"
}
refuse "revision or run does not match" "$nov" new-run stale
jq '.outcome = "failed"' "$nov" > failed.json
refuse "passing or skipped test result" failed.json hekate-package-display-nov failed
jq '.outcome = "skipped"' "$nov" > skipped-old.json
refuse "Skipped test supplied stale observations" skipped-old.json hekate-package-display-nov skipped-old
jq '.outcome = "skipped" | .tracks = []' "$nov" > skipped.json
project skipped.json hekate-package-display-nov skipped
test ! -e skipped/sequence.puml
jq -e '.omissions == [{reason:"test-skipped"}]' skipped/evidence.json > /dev/null
jq '.tracks[0].events[0:2] |= reverse' "$nov" > bad-order.json
refuse "Reply has no outstanding request" bad-order.json hekate-package-display-nov bad-order
jq '.tracks[0].events[1].correlation = "999"' "$nov" > bad-correlation.json
refuse "Reply has no outstanding request" bad-correlation.json hekate-package-display-nov bad-correlation
jq 'del(.tracks[0].events[1])' "$nov" > unanswered.json
project unanswered.json hekate-package-display-nov unanswered
jq -e '.omissions == [{track:"relay",event:"frame-1/request",reason:"no-reply-observed"}]' unanswered/evidence.json > /dev/null
jq '.tracks[0].events[0].payload = "secret"' "$nov" > payload.json
refuse "Unexpected or missing transcript fields" payload.json hekate-package-display-nov payload
sed 's/"outcome": "passed"/"outcome": "failed", "outcome": "passed"/' "$nov" > duplicate.json
refuse "duplicate JSON key" duplicate.json hekate-package-display-nov duplicate
echo "PASS failed, skipped, stale, miscorrelated and payload-bearing evidence controls"

mkdir rendered
for view in display-nov display-jul concurrent; do
  timeout -k 2s 25s "$tool" render "$assets" "$view" "rendered/$view"
  test -s "rendered/$view/sequence.svg"
  grep -Fq 'font-family="DejaVu Sans"' "rendered/$view/sequence.svg"
  jq -e '.layout == "sequence"' "rendered/$view/render.json" > /dev/null
done
timeout -k 2s 25s "$tool" render "$assets" repeated rendered/repeated
diff -ru rendered/concurrent rendered/repeated
cp -R concurrent directive
sed -i '2i!include unexpected.puml' directive/sequence.puml
code=0
timeout -k 2s 25s "$tool" render "$assets" directive rendered/directive > out 2> err || code=$?
test "$code" -eq 1
grep -Fq "Unsupported PlantUML input" err
test ! -e rendered/directive
echo "PASS pinned SVG renderer and deterministic parallel sequence"

if [[ -n "$output" ]]; then
  mkdir "$output"
  cp -R rendered/{display-nov,display-jul,concurrent} skipped "$output/"
fi
