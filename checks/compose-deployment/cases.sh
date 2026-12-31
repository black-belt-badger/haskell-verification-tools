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

# This synthetic deployment uses Hekate fixture roles and offline
# image names. Compose resolved these models without starting services.
revision=f5d91574049de275b1016fc0dad6134c081a8ef3
mkdir 'first path' 'second path' captures
for mode in default contract changed; do
  jq -n --arg rev "$revision" --arg name "$mode" --slurpfile compose "$here/fixture/$mode.json" \
    --slurpfile recipe "$here/recipe.json" '
    ($recipe[0].views[] | select(.name == $name)) as $view |
    {schema:1,checkoutRevision:$rev,configuration:$view.configuration,profiles:$view.profiles,
     files:$view.files,model:$compose[0]}' > "captures/$mode.json"
done
cp -R captures original
build() {
  "$tool" build "$1" "$2" "$here/recipe.json" "$revision" "$assets" -- \
    bash -c 'cp "$1/"*.json "$PLAN_DIAGRAMS_CAPTURE_DIR/"' fixture "$PWD/captures"
}
build --write 'first path'
for file in captures/*.json; do jq -Sc . "$file" > normalized; mv normalized "$file"; done
build --write 'second path'
a='first path/derived/repo/diagrams'
b='second path/derived/repo/diagrams'
diff -r "$a" "$b"
build --check 'first path'

jq -e '.scope=="declared-deployment" and .profiles==[] and
  [.services[].id]==["buyer","seller","unrelated"] and
  [.relationships[]|[.from,.to,.kind,.condition,.required]] ==
    [["buyer","seller","startup-dependency","service_healthy",true]] and
  .omissions == [{reason:"optional-dependency-absent",from:"buyer",to:"test-double",
    condition:"service_completed_successfully",source:["services","buyer","depends_on","test-double"]}]' \
  "$a/default/evidence.json" > /dev/null
jq -e '.profiles==["contract"] and [.services[].id]==["buyer","seller","test-double","unrelated"] and
  (.services[]|select(.id=="seller")|.image) ==
    {reference:"localhost:5000/hekate-fixture/seller:offline",source:["services","seller","image"]} and
  [.relationships[]|[.from,.to,.condition,.required]] ==
    [["buyer","seller","service_healthy",true],["buyer","test-double","service_completed_successfully",false]] and
  .omissions==[]' "$a/contract/evidence.json" > /dev/null
jq -e '.files==["compose.yaml","startup.yaml"] and
  [.relationships[].condition]==["service_started","service_completed_successfully"]' "$a/changed/evidence.json" > /dev/null
for mode in default contract changed; do test -s "$a/$mode/c4-compose.svg"; done
grep -Fq 'Startup service_healthy' "$a/default/c4-compose.puml"
grep -Fq 'Startup service_started' "$a/changed/c4-compose.puml"
if grep -rEq 'COMPOSE_PRIVATE_SENTINEL|127\.0\.0\.1|EXAMPLE_TOKEN' "$a"; then exit 1; fi
echo "PASS Compose profiles, three startup conditions and images without inferred traffic or raw configuration"

jq 'del(.model.services.buyer.depends_on.seller)' original/default.json > captures/default.json
jq '.model.services = {}' original/changed.json > captures/changed.json
if build --check 'first path' > drift.log 2>&1; then exit 1; fi
grep -Fq 'changed default/evidence.json' drift.log
build --write 'first path'
jq -e '.relationships==[]' "$a/default/evidence.json" > /dev/null
if grep -Fq 'Rel(' "$a/default/c4-compose.puml"; then exit 1; fi
jq -e '.omissions==[{reason:"no-active-services"}]' "$a/changed/evidence.json" > /dev/null
test ! -e "$a/changed/c4-compose.svg"
echo "PASS removing a startup declaration removes its edge and an empty model clears a stale diagram"

refuse() {
  local expected=$1
  if build --write 'first path' > refused.log 2>&1; then exit 1; fi
  grep -Fq "$expected" refused.log
  if grep -Fq 'COMPOSE_PRIVATE_SENTINEL' refused.log; then exit 1; fi
}
fingerprint=$(sha256sum "$a/index.json")
jq '.model.services.buyer.depends_on["test-double"].required = true' original/default.json > captures/default.json
refuse "Invalid Compose service, image, profile or startup dependency"
jq '.model.services.buyer.image = "user:COMPOSE_PRIVATE_SENTINEL@registry/invalid"' original/default.json > captures/default.json
refuse "Invalid Compose service, image, profile or startup dependency"
jq '.profiles = ["contract"]' original/default.json > captures/default.json
refuse "Compose capture does not match"
jq '.checkoutRevision = ("0" * 40)' original/default.json > captures/default.json
refuse "Compose capture does not match"
rm captures/default.json
refuse "Cannot read required Compose capture"
test "$fingerprint" = "$(sha256sum "$a/index.json")"
cp -R "$b/default" directive
sed -i '3i!include extra.puml' directive/c4-compose.puml
if "$tool" render "$assets" directive unsafe > render.log 2>&1; then exit 1; fi
grep -Fq 'Unsupported PlantUML input' render.log
test ! -e unsafe
echo "PASS stale, missing and malformed captures and extra includes fail without publishing raw values"

if [[ -n $output ]]; then
  mkdir "$output"
  cp -R "$b" "$output/full"
  cp -R "$a" "$output/reduced"
fi
