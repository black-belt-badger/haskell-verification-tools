#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'
tool=$(realpath -e -- "$1")
fixture=$(realpath -e -- "$2")
assets=$3
output=$4
here=$(cd -P -- "$(dirname "$0")" && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"

revision=f5d91574049de275b1016fc0dad6134c081a8ef3
mkdir project
tree=project/derived/repo/diagrams
view=$tree/contract
recipe=$here/recipe.json
build() {
  "$tool" build "$1" project "$recipe" "$revision" "$assets" -- \
    bash -c 'cp "$1" "$PLAN_DIAGRAMS_CAPTURE_DIR/wiring.json"' fixture "$PWD/capture.json"
}
"$fixture" wired "$revision" full.json
cp full.json capture.json
build --write
jq -Sc . full.json > capture.json
printf 'Every imported module is supposedly a component.\n' > project/README.md
build --check
jq -e '
  .scope=="in-process-wiring" and .executable=="hekate-component-fixture" and .run=="contract" and
  [.components[].id]==["RequestDecoder","BuyerPolicy","SellerDecision"] and
  all(.components[].assembledAt; .module=="Main" and .line>0 and .column>0) and
  [.relationships[]|[.from,.to,.kind]]==[
    ["RequestDecoder","BuyerPolicy","in-process-handoff"],
    ["BuyerPolicy","SellerDecision","in-process-handoff"]] and
  all(.relationships[].connectedAt; .module=="Main" and .line>0 and .column>0) and
  (.relationships[0].connectedAt != .relationships[1].connectedAt)' "$view/evidence.json" > /dev/null
grep -Fxq 'Container_Boundary(app, "hekate-component-fixture") {' "$view/c4-components.puml"
grep -Fxq 'Rel(c1, c2, "Passes result to", "In-process wiring")' "$view/c4-components.puml"
test -s "$view/c4-components.svg"
jq -e '.components==[] and .relationships==[] and .omissions==[{reason:"no-explicit-component-wiring"}]' \
  "$tree/unsupported/evidence.json" > /dev/null
test ! -e "$tree/unsupported/c4-components.svg"
if grep -rFq HEKATE_COMPONENT_PRIVATE_RAW "$tree"; then exit 1; fi
cp -R "$tree" complete
echo "PASS assembled Hekate components and typed handoffs keep their source sites; unsupported containment is omitted"

"$fixture" reduced "$revision" capture.json
if build --check > drift.log 2>&1; then exit 1; fi
grep -Fq 'contract/c4-components.svg' drift.log
build --write
jq -e '[.components[].id]==["RequestDecoder","SellerDecision"] and
    [.relationships[]|[.from,.to]]==[["RequestDecoder","SellerDecision"]]' "$view/evidence.json" > /dev/null
if grep -rFq BuyerPolicy "$view"; then exit 1; fi
cp -R "$tree" reduced

refuse() {
  if build --write > refused.log 2>&1; then exit 1; fi
  grep -Fq "$1" refused.log
  if grep -Fq HEKATE_COMPONENT_PRIVATE_RAW refused.log; then exit 1; fi
}
jq '.links[0].to="UnwiredSpoof"' full.json > capture.json
refuse "Invalid or unsupported component wiring"
jq '.run="unrelated-run"' full.json > capture.json
refuse "Component wiring does not match"
jq '.executable="an-unrelated-program"' full.json > capture.json
refuse "Component wiring does not match"
jq '.revision=("0" * 40)' full.json > capture.json
refuse "Component wiring does not match"
diff -r reduced "$tree"

jq '.views[0] = {name:"contract",kind:"c4-components"}' "$recipe" > omitted-recipe.json
recipe=$PWD/omitted-recipe.json
build --write
test ! -e "$view/c4-components.svg"
test ! -e "$view/c4-components.puml"
jq -e '.omissions[0].reason=="no-explicit-component-wiring"' "$view/evidence.json" > /dev/null
cp -R "$tree" omitted
cp -R complete/contract unsafe
sed -i '/^}/a Component(c4, "NotContained", "Haskell")' unsafe/c4-components.puml
if "$tool" render "$assets" unsafe invalid > render.log 2>&1; then exit 1; fi
grep -Fq 'Unsupported PlantUML input' render.log
test ! -e invalid
echo "PASS rewiring changes the committed tree, invalid evidence fails, and removing wiring clears the diagram"

if [[ -n $output ]]; then
  mkdir "$output"
  cp -R complete reduced omitted "$output/"
fi
