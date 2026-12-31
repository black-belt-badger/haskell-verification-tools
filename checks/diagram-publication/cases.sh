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

mkdir 'checked in' 'clean path' unowned live
cp -R "$here/fixture/derived" 'checked in/'
baseline='checked in/derived/repo/diagrams'
revision=$(jq -er .sourceRevision "$here/recipe.json")
invoke() {
  local mode=$1 project=$2 recipe=$3
  shift 3
  "$tool" build "$mode" "$project" "$recipe" "$revision" "$assets" -- "$@"
}
replay() {
  local mode=$1 project=$2 recipe=$3
  invoke "$mode" "$project" "$recipe" "$here/collect.sh" "$4"
}

replay --check 'checked in' "$here/recipe.json" passed
replay --write 'clean path' "$here/recipe.json" passed
clean='clean path/derived/repo/diagrams'
diff -r "$baseline" "$clean"
jq -e --arg rev "$revision" '.sourceRevision == $rev and (has("checkoutRevision") | not) and
  all(.views[]; (.evidenceSha256 | length) == 64)' "$clean/index.json" > /dev/null
jq -e '.protocol == "2025-11-25"' "$clean/display-nov/evidence.json" > /dev/null
jq -e '.protocol == "2026-07-28"' "$clean/display-jul/evidence.json" > /dev/null
echo "PASS versioned Hekate dependencies and both protocol views reproduce byte for byte"

printf 'manual edit\n' >> "$baseline/client/dependencies.puml"
rm -- "$baseline/display-jul/sequence.svg"
printf 'obsolete\n' > "$baseline/old.svg"
chmod u+x "$baseline/client/evidence.json"
ln -s -- "$PWD/$clean/display-nov/sequence.svg" "$baseline/display-nov/sequence.svg.link"
if replay --check 'checked in' "$here/recipe.json" passed > drift.log 2>&1; then exit 1; fi
for expected in 'changed client/dependencies.puml' 'missing display-jul/sequence.svg' \
  'unexpected old.svg' 'changed executable bit client/evidence.json' 'unexpected display-nov/sequence.svg.link'; do
  grep -Fxq "$expected" drift.log
done
grep -Fxq 'manual edit' "$baseline/client/dependencies.puml"
test ! -e "$baseline/display-jul/sequence.svg"
test -f "$baseline/old.svg"
test -x "$baseline/client/evidence.json"

mkdir 'checked in/derived/repo/formal'
printf 'other derived output\n' > 'checked in/derived/repo/formal/model.txt'
if invoke --write 'checked in' "$here/recipe.json" false; then exit 1; fi
grep -Fxq 'manual edit' "$baseline/client/dependencies.puml"
replay --write 'checked in' "$here/recipe.json" passed
diff -r "$baseline" "$clean"
test ! -x "$baseline/client/evidence.json"
grep -Fxq 'other derived output' 'checked in/derived/repo/formal/model.txt'

jq '.views |= map(select(.name != "display-jul"))' "$here/recipe.json" > reduced.json
replay --write 'checked in' reduced.json skipped
replay --check 'checked in' reduced.json skipped
test ! -e "$baseline/display-jul"
test ! -e "$baseline/display-nov/sequence.svg"
jq -e '.omissions == [{reason:"test-skipped"}]' "$baseline/display-nov/evidence.json" > /dev/null
echo "PASS drift reports edits, missing files, additions and executable bits, and regeneration removes stale views"

printf '{"schema":1,"views":[]}\n' > empty.json
mkdir -p unowned/derived/repo/diagrams
printf 'local notes\n' > unowned/derived/repo/diagrams/notes.txt
if invoke --write unowned empty.json true; then exit 1; fi
grep -Fxq 'local notes' unowned/derived/repo/diagrams/notes.txt
rm -r -- unowned/derived
ln -s -- "$PWD/checked in/derived" unowned/derived
if invoke --write unowned empty.json true; then exit 1; fi
test -L unowned/derived

git -C live init -q
git -C live -c user.email=fixture@example.invalid -c user.name=Fixture commit --allow-empty -qm 'fixture sources'
jq 'del(.sourceRevision) | .views |= map(select(.kind == "dependencies"))' "$here/recipe.json" > live.json
revision=$(git -C live rev-parse HEAD)
replay --write live live.json passed
git -C live add derived
git -C live -c user.email=fixture@example.invalid -c user.name=Fixture commit -qm 'generated diagrams'
revision=$(git -C live rev-parse HEAD)
replay --check live live.json passed
test -z "$(git -C live status --porcelain)"
echo "PASS unowned and symlinked destinations are refused and committing output causes no drift"

if [[ -n $output ]]; then
  mkdir "$output"
  cp -R "$clean" "$output/full"
  cp -R "$baseline" "$output/reduced"
  cp drift.log "$output/"
fi
