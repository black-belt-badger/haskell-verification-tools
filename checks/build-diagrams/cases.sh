#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'
tool=$(realpath -e -- "$1")
assets=$2
output=$3
root=$(cd -P -- "$(dirname "$0")/../.." && pwd)
here="$root/checks/build-diagrams"
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"

for project in 'stack project' 'cabal project'; do
  mkdir "$project"
  cp "$here"/fixture/* "$project/"
done
sed 's/^packages: .*/packages: [.]/' "$root/stack.yaml" > 'stack project/stack.yaml'
cp "$root/stack.yaml.lock" 'stack project/'
printf 'remote-repo-cache: %s\n' "$PWD/cabal project/cache" > 'cabal project/cabal.config'

revision=f5d91574049de275b1016fc0dad6134c081a8ef3
jq '.views += [{name:"native",kind:"dependencies",plan:"probe-plan.json",package:"probe",component:"lib",configuration:"cabal-probe"}]' \
  "$here/recipe.json" > cabal.json
build() {
  local project=$1 recipe=$2 destination=$3
  shift 3
  "$tool" build "$project" "$recipe" "$revision" "$assets" "$destination" -- "$@"
}
for phase in cold warm; do
  for backend in stack cabal; do
    recipe="$here/recipe.json"
    if [[ $backend == cabal ]]; then recipe=cabal.json; fi
    start=$SECONDS
    build "$backend project" "$recipe" "$backend-$phase" "$here/producer.sh" "$backend" "$revision"
    echo "Built $backend $phase in $((SECONDS - start))s including diagrams"
  done
done
diff -r stack-cold stack-warm
diff -r cabal-cold cabal-warm
for view in client shared display-nov display-jul display-skip; do
  diff -r "stack-cold/$view" "cabal-cold/$view"
done
jq -e --arg revision "$revision" '
  .checkoutRevision == $revision and
  [.views[].name] == ["client","display-jul","display-nov","display-skip","shared"] and
  (.views[] | select(.name == "display-skip") | .render == null)
' stack-cold/index.json > /dev/null
jq -e 'any(.nodes[]; .package=="probe" and .component=="lib")' cabal-cold/native/evidence.json > /dev/null
jq -e 'any(.nodes[]; .module=="Hekate.Wire" and .captured)' stack-cold/shared/evidence.json > /dev/null
jq -e '.protocol == "2025-11-25"' stack-cold/display-nov/evidence.json > /dev/null
jq -e '.protocol == "2026-07-28"' stack-cold/display-jul/evidence.json > /dev/null
test -s stack-cold/display-nov/sequence.svg
test -s stack-cold/display-jul/sequence.svg
jq -e '.omissions == [{reason:"test-skipped"}]' stack-cold/display-skip/evidence.json > /dev/null
test ! -e stack-cold/display-skip/sequence.svg
echo "PASS Stack and Cabal cold and warm builds, both Hekate dates, resolved imports and the fresh Cabal plan"

jq '.views |= map(select(.name == "client"))' "$here/recipe.json" > library.json
build 'stack project' library.json library "$here/producer.sh" stack "$revision"
diff -r stack-cold/client library/client
jq -e '[.views[].name]==["client"]' library/index.json > /dev/null
test "$(find library -mindepth 1 -maxdepth 1 -type d | wc -l)" -eq 1
printf '{"schema":1,"views":[]}\n' > empty.json
build . empty.json empty true
jq -e '.views == []' empty/index.json > /dev/null
status=0
build . empty.json failed bash -c 'exit 23' || status=$?
test "$status" -eq 23
test ! -e failed
if build . "$here/recipe.json" missing true; then exit 1; fi
test ! -e missing
if build . empty.json empty false; then exit 1; fi
jq -e '.views == []' empty/index.json > /dev/null
echo "PASS removed views, valid empty recipe, failed build, missing fresh evidence and existing output"

if [[ -n $output ]]; then
  mkdir "$output"
  cp -R stack-cold cabal-cold library empty "$output/"
fi
