#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'
tool=$(realpath -e -- "$1")
here=$(cd -P -- "$(dirname "$0")" && pwd)
output=${2:-}
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"

revision=f5d91574049de275b1016fc0dad6134c081a8ef3
generate() {
  timeout -k 1s 5s "$tool" "$1" "$PWD" "$2" "$3" "$4" "$revision" "$5"
}
default="$here/default.json"
verification="$here/verification.json"
generate "$default" hekate-client lib default client
generate "$default" hekate-server lib default server
generate "$default" hekate-shared lib default shared
generate "$default" triage exe:triage default triage
generate "$default" hekate-tests test:hekate-test default tests-off
generate "$verification" hekate-tests test:hekate-test wire-tests tests-on

# Check the actual edges from each selected root, without counting reachability as a direct edge.
root_library_edges() {
  jq -c '
    . as $g | [.directEdges[] | select(.from == $g.root and .planField == "depends")
    | .to as $id | $g.nodes[] | select(.id == $id) | .package] | sort' "$1/evidence.json"
}
test "$(root_library_edges client)" = '["base","hekate-shared"]'
test "$(root_library_edges server)" = '["base","hekate-shared"]'
test "$(root_library_edges shared)" = '["base"]'
test "$(root_library_edges triage)" = '["base","hekate-client","hekate-shared"]'
test "$(root_library_edges tests-off)" = '["base","hekate-client","hekate-server","hekate-shared"]'
test "$(root_library_edges tests-on)" = '["base","hekate-client","hekate-server","hekate-shared","warp"]'
jq -e '.configuration == "wire-tests" and .checkoutRevision == "f5d91574049de275b1016fc0dad6134c081a8ef3" and
       (.root as $root | any(.nodes[]; .id == $root and .flags."wire-tests" == true))' tests-on/evidence.json > /dev/null
jq -e '.root as $root | any(.nodes[]; .id == $root and .flags."wire-tests" == false)' tests-off/evidence.json > /dev/null
jq -e '. as $g |
       any(.directEdges[]; .from == $g.root and .planField == "exe-depends" and
             (.to as $id | any($g.nodes[]; .id == $id and .component == "exe:hspec-discover"))) and
       any(.indirectFromRoot[]; . as $id | any($g.nodes[]; .id == $id and .package == "hspec-discover" and .component == "lib"))' \
   tests-on/evidence.json > /dev/null
generate "$verification" hekate-client lib default client-with-wire-plan
diff -ru client client-with-wire-plan
echo "PASS Hekate libraries, Triage, flag-isolated test edge, tool edge and indirect node"

for dir in client server shared triage tests-off tests-on; do
  jq -r '.directEdges[] | "\(.from) --> \(.to) : \(.planField)"' "$dir/evidence.json" > expected.edges
  grep -F ' --> ' "$dir/dependencies.puml" > actual.edges
  cmp expected.edges actual.edges
done
mkdir another
jq '."install-plan" |= (reverse | map(if ."pkg-src".type? == "local"
  then ."pkg-src".path = "/different/checkout" else . end))' "$default" > another/plan.json
(cd another && generate plan.json hekate-client lib default out)
diff -ru client another/out
echo "PASS PlantUML edges match evidence and outputs are stable across paths and plan order"

jq '."install-plan" |= map(if ."pkg-name" == "warp" then
  .components = {"lib":{depends:.depends,"exe-depends":[]},
                 "lib:alternate":{depends:.depends,"exe-depends":[]}} |
  del(."component-name", .depends, ."exe-depends") else . end)' "$verification" > ambiguous.json
generate ambiguous.json hekate-tests test:hekate-test wire-tests ambiguous
jq -e '. as $g | [.nodes[] | select(.package == "warp")] as $warp |
   ($warp | length == 1) and ($warp[0].component == null) and
   ($warp[0].componentCandidates == ["lib","lib:alternate"]) and
   any(.omissions[]; .node == $warp[0].id) and all(.directEdges[]; .from != $warp[0].id)' ambiguous/evidence.json > /dev/null
echo "PASS ambiguous dependency remains a unit without invented outgoing edges"

refuse() {
  local expected=$1
  shift
  local status=0
  generate "$@" > out 2> err || status=$?
  test "$status" -eq 1
  grep -Fq -- "$expected" err
}
refuse "missing hekate-client test:hekate-test" "$default" hekate-client test:hekate-test default missing
test ! -e missing
jq '."install-plan" |= map(select(."pkg-name" != "warp"))' "$verification" > malformed.json
refuse "missing dependency warp-" malformed.json hekate-tests test:hekate-test wire-tests malformed
test ! -e malformed
cp client/evidence.json original.json
refuse "already exists" "$default" hekate-client lib default client
cmp original.json client/evidence.json
echo "PASS missing root, invalid dependency and existing destination are refused"
if [[ -n "$output" ]]; then
  mkdir "$output"
  cp -R client server shared triage tests-off tests-on "$output/"
fi
