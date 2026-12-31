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

mkdir 'first path' 'second path' captures
cp "$here/fixture/build-receipts.json" captures/
revision=$(jq -er .checkoutRevision captures/build-receipts.json)
jq -n --arg rev "$revision" --slurpfile fixture "$here/../kubernetes-deployment/fixture/resources.json" \
  --slurpfile recipe "$here/recipe.json" '
  $recipe[0].views[1] as $view |
  {schema:1,checkoutRevision:$rev,configuration:$view.configuration,defaultNamespace:$view.defaultNamespace,
   files:$view.files,resources:($fixture[0] | .items |= map(
     if .kind=="Deployment" then
       (if .metadata.namespace=="preview" then "b"
        elif .metadata.name=="seller-canary" then "d"
        else "a" end) as $digest |
       .spec.template.spec.containers[0].image += ("@sha256:" + ($digest * 64))
     else . end))}' > captures/kubernetes.json
cp -R captures original
build() {
  "$tool" build "$1" "$2" "$here/recipe.json" "$revision" "$assets" -- \
    bash -c 'cp "$1/"*.json "$PLAN_DIAGRAMS_CAPTURE_DIR/"' fixture "$PWD/captures"
}
build --write 'first path'
jq -S '.resources.items |= reverse' original/kubernetes.json > captures/kubernetes.json
jq -S '.artifacts |= reverse' original/build-receipts.json > captures/build-receipts.json
build --write 'second path'
a='first path/derived/repo/diagrams'
b='second path/derived/repo/diagrams'
diff -r "$a" "$b"
build --check 'first path'
jq -e '
 .scope == "declared-build-binding" and
 [.relationships[] | [.declaration.workload.namespace,.declaration.container,.build.id,.build.digest]] ==
   [["laboratory","seller","seller-image",("sha256:"+("a"*64))]] and
 .relationships[0].declaration.source == ["spec","template","spec","containers","seller","image"] and
 any(.omissions[]; .declaration.workload.namespace=="preview" and
   .reason == "ambiguous-image-artifact" and .candidateCount == 2)
' "$a/join/evidence.json" > /dev/null
jq -e '[.omissions[] | select(.reason=="no-pinned-image-digest") | .declaration.container] == ["trace-agent","buyer"] and
  any(.omissions[]; .declaration.workload.name=="seller-canary" and .reason=="no-matching-image-artifact")' \
  "$a/join/evidence.json" > /dev/null
jq -e 'all(.relationships[]; .kind=="declared-routing-selection") and (.relationships | length)==2' \
  "$a/deploy/evidence.json" > /dev/null
test -s "$a/join/c4-image-joins.svg"
grep -Fq 'Image digest matches' "$a/join/c4-image-joins.puml"
if grep -rEq 'IMAGE_JOIN_PRIVATE_SENTINEL|KUBE_PRIVATE_SENTINEL' "$a"; then exit 1; fi
echo "PASS digest joins preserve namespace and build provenance; tags, mismatches and ambiguous receipts are omitted"

jq '.artifacts += [{id:"seller-rebuild",receipt:"build/seller-rebuild.json",
    metadata:{"containerimage.digest":("sha256:"+("a"*64))}}]' original/build-receipts.json > captures/build-receipts.json
if build --check 'first path' > drift.log 2>&1; then exit 1; fi
grep -Fq 'changed join/evidence.json' drift.log
build --write 'first path'
test ! -e "$a/join/c4-image-joins.svg"
jq -e '.relationships==[] and ([.omissions[]| select(.reason=="ambiguous-image-artifact")] | length)==2' \
  "$a/join/evidence.json" > /dev/null
diff -r "$a/deploy" "$b/deploy"
echo "PASS adding a competing receipt removes a stale join without changing deployment routing"

refuse() {
  local expected=$1
  if build --write 'first path' > refused.log 2>&1; then exit 1; fi
  grep -Fq "$expected" refused.log
  if grep -Fq 'IMAGE_JOIN_PRIVATE_SENTINEL' refused.log; then exit 1; fi
}
fingerprint=$(sha256sum "$a/index.json")
jq '.configuration = "other-build"' original/build-receipts.json > captures/build-receipts.json
refuse "Image build receipts do not match"
jq '.checkoutRevision = ("0"*40)' original/build-receipts.json > captures/build-receipts.json
refuse "Image build receipts do not match"
jq '.artifacts += [.artifacts[0]]' original/build-receipts.json > captures/build-receipts.json
refuse "Duplicate image artifact ID or receipt"
jq '.artifacts[0].metadata."containerimage.digest" = "IMAGE_JOIN_PRIVATE_SENTINEL"' \
  original/build-receipts.json > captures/build-receipts.json
refuse "Invalid image build receipts"
rm captures/build-receipts.json
refuse "Cannot read required image build receipts"
test "$fingerprint" = "$(sha256sum "$a/index.json")"
echo "PASS malformed, duplicate, stale and missing receipts leave published evidence intact"

if [[ -n $output ]]; then
  mkdir "$output"
  cp -R "$b" "$output/full"
  cp -R "$a" "$output/ambiguous"
fi
