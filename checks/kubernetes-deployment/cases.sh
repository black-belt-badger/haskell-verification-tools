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

# Frozen Hekate-style rendered resources. The source pin labels
# the Hekate example this fixture models, with synthetic workloads.
revision=f5d91574049de275b1016fc0dad6134c081a8ef3
mkdir 'first path' 'second path'
jq -n --arg rev "$revision" --slurpfile resources "$here/fixture/resources.json" \
  --slurpfile recipe "$here/recipe.json" '
  $recipe[0].views[0] as $view |
  {schema:1,checkoutRevision:$rev,configuration:$view.configuration,defaultNamespace:$view.defaultNamespace,
   files:$view.files,resources:$resources[0]}' > original.json
cp original.json capture.json
build() {
  "$tool" build "$1" "$2" "$here/recipe.json" "$revision" "$assets" -- \
    bash -c 'if [[ -f "$1" ]]; then cp "$1" "$PLAN_DIAGRAMS_CAPTURE_DIR/kubernetes.json"; fi' fixture "$PWD/capture.json"
}
build --write 'first path'
jq -S '.resources.items |= reverse' original.json > capture.json
build --write 'second path'
a='first path/derived/repo/diagrams/hekate'
b='second path/derived/repo/diagrams/hekate'
diff -r "$a" "$b"
build --check 'first path'
jq -e '
 .scope == "declared-deployment" and .defaultNamespace == "laboratory" and
 [.relationships[] | [.from.namespace,.from.name,.to.namespace,.to.name,.kind]] ==
   [["laboratory","seller","laboratory","seller","declared-routing-selection"],
    ["preview","seller","preview","seller","declared-routing-selection"]] and
 all(.relationships[]; .targetPath == ["spec","template","metadata","labels"]) and
 (.podTargets[] | select(.workload.namespace == "laboratory" and .workload.name == "seller") |
  .workload.kind == "Deployment" and .podPath == ["spec","template"] and .declaredReplicas == 3 and
  [.containers[] | [.name,.role]] == [["seller","regular"],["trace-agent","sidecar"]]) and
 ([.omissions[] | .reason] | sort) == ["external-name","no-matching-pod-labels","no-selector","unsupported-resources"]
' "$a/evidence.json" > /dev/null
test -s "$a/c4-kubernetes.svg"
grep -Fq 'Deployment pod template' "$a/c4-kubernetes.puml"
grep -Fq '"laboratory/seller"' "$a/c4-kubernetes.puml"
grep -Fq '"preview/seller"' "$a/c4-kubernetes.puml"
if grep -rEq 'KUBE_PRIVATE_SENTINEL|private-topology|trace-agent' "$a/c4-kubernetes.puml" "$a/c4-kubernetes.svg"; then exit 1; fi
if grep -rEq 'KUBE_PRIVATE_SENTINEL|private-topology' "$a"; then exit 1; fi
echo "PASS Kubernetes namespace isolation, exact template label matching, and distinct workload and sidecar provenance"

jq '(.resources.items[] | select(.kind=="Service" and .metadata.name=="seller" and (.metadata.namespace|not)).spec.selector.lane) = "canary"' \
  original.json > capture.json
if build --check 'first path' > drift.log 2>&1; then exit 1; fi
grep -Fq 'changed hekate/evidence.json' drift.log
build --write 'first path'
jq -e '[.relationships[] | [.from.namespace,.to.namespace,.to.name]] ==
  [["laboratory","laboratory","seller-canary"],["preview","preview","seller"]]' "$a/evidence.json" > /dev/null
jq -e '.podTargets[] | select(.workload.name=="seller-canary") | .declaredReplicas==0' "$a/evidence.json" > /dev/null
cp -R "$a" switched
jq '(.resources.items[] | select(.kind=="Service" and .metadata.name=="seller" and (.metadata.namespace|not)).spec) |= del(.selector)' \
  original.json > capture.json
build --write 'first path'
jq -e '[.relationships[].from.namespace] == ["preview"]' "$a/evidence.json" > /dev/null
echo "PASS selector change and removal affect only their namespace and produce no live endpoint claim"

refuse() {
  local expected=$1
  if build --write 'first path' > refused.log 2>&1; then exit 1; fi
  grep -Fq "$expected" refused.log
  if grep -Fq 'KUBE_PRIVATE_SENTINEL' refused.log; then exit 1; fi
}
fingerprint=$(sha256sum "$a/evidence.json")
jq '.resources.items += [.resources.items[0]]' original.json > capture.json
refuse "Duplicate Kubernetes resource identity"
jq '.resources.items[0].spec.template.spec.containers[0].image = "KUBE_PRIVATE_SENTINEL@invalid"' original.json > capture.json
refuse "Invalid Kubernetes resource"
jq '.defaultNamespace = "old-namespace"' original.json > capture.json
refuse "Kubernetes capture does not match"
jq '.checkoutRevision = ("0" * 40)' original.json > capture.json
refuse "Kubernetes capture does not match"
rm capture.json
if build --check 'first path' > missing.log 2>&1; then exit 1; fi
grep -Fq 'Cannot read required Kubernetes capture' missing.log
test "$fingerprint" = "$(sha256sum "$a/evidence.json")"
jq '.resources.items |= map(select(.kind=="Secret"))' original.json > capture.json
build --write 'first path'
jq -e '[.omissions[].reason]==["unsupported-resources","no-supported-resources"]' "$a/evidence.json" > /dev/null
test ! -e "$a/c4-kubernetes.svg"
echo "PASS malformed, duplicate, stale and missing input fails; an unsupported-only capture clears an obsolete view"

if [[ -n $output ]]; then
  mkdir "$output"
  cp -R "$b" "$output/full"
  cp -R switched "$output/"
  cp -R "$a" "$output/omitted"
fi
