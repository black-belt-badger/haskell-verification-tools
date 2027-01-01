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

revision=f5d91574049de275b1016fc0dad6134c081a8ef3
mkdir project
jq -n --arg rev "$revision" --slurpfile model "$here/resolved.json" '
  {schema:1,checkoutRevision:$rev,configuration:"contract",profiles:["contract"],
   files:["compose.yaml","external.yaml"],model:$model[0]}' > original.json
cp original.json capture.json

build() {
  "$tool" build "$1" project "$here/recipe.json" "$revision" "$assets" -- \
    bash -c 'cp "$1" "$PLAN_DIAGRAMS_CAPTURE_DIR/compose.json"' fixture "$PWD/capture.json"
}
tree=project/derived/repo/diagrams
view=$tree/deployment

build --write
jq -Sc . original.json > capture.json
printf 'A maintainer uses an unrelated deployment.\n' > project/README.md
build --check
jq -e '
  .scope=="declared-system-context" and .configuration=="contract" and .profiles==["contract"] and
  .system=={id:"hekate-fixture",source:["model","name"]} and
  .externalParticipants==[{id:"fixture-relay"}] and .omissions==[] and
  .relationships==[{from:"hekate-fixture",to:"fixture-relay",kind:"declared-external-link",declaredIn:[
    {service:"buyer",alias:"relay",source:["model","services","buyer","external_links","0"]},
    {service:"seller",alias:"fixture-relay",source:["model","services","seller","external_links","0"]}]}]' \
  "$view/evidence.json" > /dev/null
grep -Fxq 'System(c1, "hekate-fixture", "Compose project")' "$view/c4-context.puml"
grep -Fxq 'System_Ext(c2, "fixture-relay", "External Compose link target")' "$view/c4-context.puml"
grep -Fxq 'Rel(c1, c2, "Declares external link", "Compose configuration")' "$view/c4-context.puml"
test -s "$view/c4-context.svg"
if grep -rEq 'COMPOSE_PRIVATE_SENTINEL|127\.0\.0\.1|EXAMPLE_TOKEN|Person\(|Startup service_healthy' "$tree"; then exit 1; fi
jq -e '.externalParticipants==[] and .relationships==[] and .omissions==[{reason:"no-system-boundary"}]' \
  "$tree/library/evidence.json" > /dev/null
test ! -e "$tree/library/c4-context.svg"
cp -R "$tree" complete
echo "PASS C4 context aggregates declared external links and preserves their Compose sources"

jq '.model.services.buyer.external_links=["seller","fixture-relay:relay","other-peer:relay"] |
    del(.model.services.seller.external_links)' original.json > capture.json
if build --check > drift.log 2>&1; then exit 1; fi
grep -Fq 'deployment/c4-context.svg' drift.log
build --write
jq -e '.externalParticipants==[] and .relationships==[] and [.omissions[].reason]==
  ["no-distinct-external-link","target-matches-project-identity",
   "ambiguous-external-link-alias","ambiguous-external-link-alias"]' "$view/evidence.json" > /dev/null
test ! -e "$view/c4-context.svg"
test ! -e "$view/c4-context.puml"
echo "PASS internal and ambiguous targets produce omissions and remove the previous context view"

jq 'del(.model.services[].external_links)' original.json > capture.json
build --write
jq -e '.relationships==[] and .omissions==[{reason:"no-distinct-external-link"}]' "$view/evidence.json" > /dev/null
cp -R "$tree" omitted
refuse() {
  if build --write > refused.log 2>&1; then exit 1; fi
  grep -Fq "$1" refused.log
  if grep -Fq COMPOSE_PRIVATE_SENTINEL refused.log; then exit 1; fi
}
jq '.checkoutRevision=("0" * 40)' original.json > capture.json
refuse "Compose capture does not match"
jq '.model.services.buyer.external_links=["COMPOSE_PRIVATE_SENTINEL!unsafe"]' original.json > capture.json
refuse "Invalid Compose external link identifier"
diff -r omitted "$tree"
cp -R complete/deployment unsafe
sed -i '/^System_Ext/i Person(c3, "Operator")' unsafe/c4-context.puml
if "$tool" render "$assets" unsafe invalid > render.log 2>&1; then exit 1; fi
grep -Fq 'Unsupported PlantUML input' render.log
test ! -e invalid
echo "PASS absent evidence, stale input and renderer restrictions"

if [[ -n $output ]]; then
  mkdir "$output"
  cp -R complete omitted "$output/"
fi
