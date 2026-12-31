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

# The Hekate-style roles are synthetic. Terraform generated both plans
# using only its built-in terraform_data resource.
revision=f5d91574049de275b1016fc0dad6134c081a8ef3
mkdir 'first path' 'second path'
capture() {
  jq -n --arg rev "$revision" --slurpfile plan "$1" --slurpfile recipe "$here/recipe.json" '
    $recipe[0].views[0] as $view |
    {schema:1,checkoutRevision:$rev,configuration:$view.configuration,files:$view.files,plan:$plan[0]}'
}
capture "$here/fixture/pending.json" > pending.json
capture "$here/fixture/known.json" > known.json
cp pending.json capture.json
build() {
  "$tool" build "$1" "$2" "$here/recipe.json" "$revision" "$assets" -- \
    bash -c 'if [[ -f "$1" ]]; then cp "$1" "$PLAN_DIAGRAMS_CAPTURE_DIR/terraform.json"; fi' fixture "$PWD/capture.json"
}
build --write 'first path'
jq -S '.plan.resource_changes |= reverse | .plan.configuration.root_module.resources |= reverse' \
  pending.json > capture.json
build --write 'second path'
a='first path/derived/repo/diagrams/hekate'
b='second path/derived/repo/diagrams/hekate'
diff -r "$a" "$b"
build --check 'first path'
jq -e '
 .scope == "planned-provisioning" and (.resources | length) == 5 and
 [.relationships[] | [.from,.to,.kind,(.valueStatus // null)]] ==
   [["terraform_data.audit","terraform_data.seller","provisioning-dependency",null],
    ["terraform_data.buyer","terraform_data.seller","configuration-reference","unknown-after-apply"],
    ["terraform_data.worker","terraform_data.seller","configuration-reference","known"]] and
 (.resources[] | select(.address=="terraform_data.buyer") | .action=="create" and .unknownAttributeCount==3) and
 .omissions == [{reason:"unsupported-or-removed-resources",count:1}]
' "$a/evidence.json" > /dev/null
test -s "$a/c4-terraform.svg"
grep -Fq 'Provisioning dependency' "$a/c4-terraform.puml"
grep -Fq 'create / unknown fields 3' "$a/c4-terraform.puml"
if grep -rEq 'TERRAFORM_PRIVATE|HEKATE_SYNTHETIC_TERRAFORM_VALUE' "$a" "$b"; then exit 1; fi
echo "PASS Terraform provisioning dependencies, known references and unknown-after-apply values stay distinct"

cp known.json capture.json
if build --check 'first path' > drift.log 2>&1; then exit 1; fi
grep -Fq 'changed hekate/evidence.json' drift.log
build --write 'first path'
jq -e '
 (.relationships[] | select(.from=="terraform_data.buyer") | .valueStatus=="known") and
 (.resources[] | select(.address=="terraform_data.buyer") | .unknownAttributeCount==2)
' "$a/evidence.json" > /dev/null
cp -R "$a" known
jq '(.plan.configuration.root_module.resources[] | select(.address=="terraform_data.buyer").expressions.input) |= del(.references)' \
  known.json > capture.json
build --write 'first path'
jq -e '[.relationships[].from] == ["terraform_data.audit","terraform_data.worker"]' "$a/evidence.json" > /dev/null
echo "PASS a newly known value updates drift and removing a reference removes only its relationship"

refuse() {
  local expected=$1
  if build --write 'first path' > refused.log 2>&1; then exit 1; fi
  grep -Fq "$expected" refused.log
  if grep -Fq 'TERRAFORM_PRIVATE_SENTINEL' refused.log; then exit 1; fi
}
fingerprint=$(sha256sum "$a/evidence.json")
jq '.plan.complete = false' pending.json > capture.json
refuse "Invalid, incomplete or unsupported Terraform plan capture"
jq '.plan.resource_changes[0].change.after_unknown.id = "TERRAFORM_PRIVATE_SENTINEL"' pending.json > capture.json
refuse "Invalid, incomplete or unsupported Terraform plan capture"
jq '.plan.resource_changes += [.plan.resource_changes[0]]' pending.json > capture.json
refuse "Duplicate Terraform resource address"
jq '.checkoutRevision = ("0" * 40)' pending.json > capture.json
refuse "Terraform capture does not match"
rm capture.json
if build --check 'first path' > missing.log 2>&1; then exit 1; fi
grep -Fq 'Cannot read required Terraform capture' missing.log
test "$fingerprint" = "$(sha256sum "$a/evidence.json")"
jq '.plan.resource_changes |= map(.change.actions=["delete"] | .change.after=null)' pending.json > capture.json
build --write 'first path'
jq -e 'any(.omissions[]; .reason == "no-supported-planned-resources") and .resources==[]' "$a/evidence.json" > /dev/null
test ! -e "$a/c4-terraform.svg"
cp -R "$b" directive
sed -i '3i!include extra.puml' directive/c4-terraform.puml
if "$tool" render "$assets" directive unsafe > render.log 2>&1; then exit 1; fi
grep -Fq 'Unsupported PlantUML input' render.log
test ! -e unsafe
echo "PASS invalid, incomplete, duplicate, stale and missing captures fail; plans with no supported resources clear stale output"

if [[ -n $output ]]; then
  mkdir "$output"
  cp -R "$b" "$output/pending"
  cp -R known "$output/"
  cp -R "$a" "$output/omitted"
fi
