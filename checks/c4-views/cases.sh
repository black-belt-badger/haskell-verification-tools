#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'
tool=$(realpath -e -- "$1")
assets=$2
output=$3
here=$(cd -P -- "$(dirname "$0")" && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"

mkdir 'first path' 'second path' inputs
cp "$here/../plan-diagrams/default.json" inputs/plan.json
# A completed release row was emitted only after the installed buyer
# and seller were both observed exiting successfully. Their exit times
# are unknown, so the two wait results have independent tracks.
for date in nov jul; do
  jq '.tracks += [
    {id:"buyer-wait",events:[{ref:"wait/buyer",kind:"exit",from:"buyer"}]},
    {id:"seller-wait",events:[{ref:"wait/seller",kind:"exit",from:"seller"}]}]' \
    "$here/../sequence-diagrams/display-$date.json" > "inputs/$date.json"
done
cp -R inputs original
revision=$(jq -er .sourceRevision "$here/recipe.json")
build() {
  "$tool" build "$1" "$2" "$here/recipe.json" "$revision" "$assets" -- \
    bash -c 'cp "$1/"*.json "$PLAN_DIAGRAMS_CAPTURE_DIR/"' fixture "$PWD/inputs"
}
build --write 'first path'
build --check 'first path'
echo 'Deploy the library behind an imaginary datastore.' > 'second path/README.md'
build --write 'second path'
a='first path/derived/repo/diagrams'
b='second path/derived/repo/diagrams'
diff -r "$a" "$b"
jq -e '.containers == [] and .relationships == [] and .omissions == [{reason:"no-runtime-evidence"}]' "$a/library/evidence.json"
test ! -e "$a/library/c4-containers.svg"
test -s "$a/shared-dependencies/dependencies.svg"

for date in nov jul; do
  jq -e '[.containers[].id] == ["buyer","seller"] and
    ([.containers[].observedIn[].event.ref] | sort) == ["wait/buyer","wait/seller"] and
    ([.relationships[] | [.from,.to]] == [["buyer","seller"],["seller","buyer"]])' "$a/$date-containers/evidence.json" > /dev/null
  jq -e --slurpfile capture "inputs/$date.json" '
    .scope == "test-run" and .track == "relay" and
    [.relationships[].observedIn.event] == $capture[0].tracks[0].events' "$a/$date-dynamic/evidence.json" > /dev/null
  test -s "$a/$date-containers/c4-containers.svg"
  test -s "$a/$date-dynamic/c4-dynamic.svg"
done
grep -Fq 'notifications/initialized' "$a/nov-dynamic/c4-dynamic.puml"
grep -Fq 'server/discover' "$a/jul-dynamic/c4-dynamic.puml"
echo "PASS C4 test-scoped processes and per-track protocol events for both Hekate dates; no library runtime view"

jq '(.tracks[] | select(.id == "relay").events) |= .[0:-2] |
    .tracks |= map(select(.id != "seller-wait"))' original/nov.json > inputs/nov.json
build --write 'first path'
jq -e '[.containers[].id] == ["buyer"] and .relationships == [] and
  any(.omissions[]; .reason == "unconfirmed-process")' "$a/nov-containers/evidence.json" > /dev/null
test ! -e "$a/nov-dynamic/c4-dynamic.svg"
jq -e '.omissions[0].reason == "no-observed-interactions" and
    all(.omissions[]; .event? != "frame-4/request" and .event? != "frame-4/reply")' "$a/nov-dynamic/evidence.json" > /dev/null

jq '.outcome = "skipped" | .tracks = []' original/jul.json > inputs/jul.json
build --write 'first path'
jq -e '.omissions == [{reason:"test-skipped"}]' "$a/jul-containers/evidence.json" > /dev/null
test ! -e "$a/jul-containers/c4-containers.svg"
echo "PASS removing process or exchange evidence and skipping runs removes obsolete C4 output"

fingerprint=$(sha256sum "$a/index.json")
jq '.tracks[0].events[0].opaque = "C4_PRIVATE_SENTINEL"' original/nov.json > inputs/nov.json
if build --write 'first path' > refused.log 2>&1; then exit 1; fi
grep -Fq 'Missing, invalid or stale C4 transcript' refused.log
if grep -rFq 'C4_PRIVATE_SENTINEL' refused.log "$a" "$b"; then exit 1; fi
jq '.run = "old-run"' original/nov.json > inputs/nov.json
if build --check 'first path' > stale.log 2>&1; then exit 1; fi
grep -Fq 'Missing, invalid or stale C4 transcript' stale.log
rm inputs/nov.json
if build --check 'first path' > missing.log 2>&1; then exit 1; fi
grep -Fq 'Missing, invalid or stale C4 transcript' missing.log
test "$(sha256sum "$a/index.json")" = "$fingerprint"

cp -R "$b/nov-containers" directive
sed -i '3i!include extra.puml' directive/c4-containers.puml
if "$tool" render "$assets" directive unsafe > render.log 2>&1; then exit 1; fi
grep -Fq 'Unsupported PlantUML input' render.log
test ! -e unsafe
echo "PASS invalid, stale and missing captures, payload redaction and extra includes"

if [[ -n $output ]]; then
  mkdir "$output"
  cp -R "$b" "$output/full"
  cp -R "$a" "$output/omissions"
fi
