#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'
tool=$(realpath -e -- "$1")
output=${2:-}
here=$(cd -P -- "$(dirname "$0")" && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"

plan="$here/../plan-diagrams/default.json"
revision=f5d91574049de275b1016fc0dad6134c081a8ef3
unit=$(jq -er '."install-plan"[] | select(."pkg-name" == "hekate-shared" and ."component-name" == "lib") | .id' "$plan")
plugin=Verification.GHC.ImportEvidence

capture() {
  local work=$1 configuration=$2 module=$3
  shift 3
  mkdir -p "$work"/{captures,objects}
  cp -R "$here/fixture/Hekate" "$work/"
  cat > "$work/Hekate/$module.hs" <<EOF
{-# LANGUAGE CPP #-}
module Hekate.$module where
#ifdef DIAGRAM_WIRE
import qualified Hekate.Wire as Selected ()
#else
import qualified Hekate.Definition as Selected ()
#endif
import Hekate.Shared ()
EOF
  timeout -k 2s 20s ghc --make -fno-code -fforce-recomp -i"$work" -outputdir "$work/objects" \
    -this-unit-id "$unit" -package module-import-evidence -package aeson -package bytestring \
    -package deepseq -package scientific -package text -fplugin="$plugin" \
    -fplugin-opt="$plugin:$PWD/$work/captures" -fplugin-opt="$plugin:$configuration" \
    -fplugin-opt="$plugin:$revision" "$@" "$work/Hekate/$module.hs"
  printf '%s\n' Hekate.Clock Hekate.Contract Hekate.Definition Hekate.Shared Hekate.Wire "Hekate.$module" > "$work/modules"
}
diagram() {
  timeout -k 1s 5s "$tool" modules "$plan" "$PWD" hekate-shared lib "$1" "$revision" "$2" "$3" "$4"
}
targets() {
  jq -c --arg name "$2" '
    . as $g | [.directImports[] | . as $e |
      select(any($g.nodes[]; .id == $e.from and .module == $name)) |
      .to as $id | $g.nodes[] | select(.id == $id) | .module] | sort' "$1/evidence.json"
}

capture 'first path' default ImportProbe
capture 'second path' default ImportProbe
capture 'wire path' wire ImportProbe -DDIAGRAM_WIRE
capture 'renamed path' wire RenamedProbe -DDIAGRAM_WIRE
diagram default 'first path/modules' 'first path/captures' default
diagram default 'second path/modules' 'second path/captures' repeated
diagram wire 'wire path/modules' 'wire path/captures' wire
diagram wire 'renamed path/modules' 'renamed path/captures' renamed

diff -ru default repeated
test "$(targets default Hekate.Shared)" = '["Hekate.Clock","Hekate.Contract","Hekate.Definition","Hekate.Wire","Prelude"]'
test "$(targets default Hekate.ImportProbe)" = '["Hekate.Definition","Hekate.Shared","Prelude"]'
test "$(targets wire Hekate.ImportProbe)" = '["Hekate.Shared","Hekate.Wire","Prelude"]'
test "$(targets renamed Hekate.RenamedProbe)" = '["Hekate.Shared","Hekate.Wire","Prelude"]'
jq -e --arg unit "$unit" '
  all(.nodes[]; if .captured then .unit == $unit else .unit != $unit end) and
  any(.nodes[]; .module == "Data.Aeson" and (.unit | startswith("aeson-")) and (.captured | not)) and
  all(.nodes[]; .module != "Hekate.ImportProbe")' renamed/evidence.json > /dev/null
jq -e '. as $g | any(.directImports[]; . as $edge |
    any($g.nodes[]; .id == $edge.from and .module == "Hekate.Shared") and
    any($g.nodes[]; .id == $edge.to and .module == "Hekate.Clock") and
    any(.sites[]; .line == 7 and .column == 1))' default/evidence.json > /dev/null
for view in default wire renamed; do
  jq -r '.directImports[] | "\(.from) --> \(.to)"' "$view/evidence.json" > expected.edges
  grep -F ' --> ' "$view/modules.puml" > actual.edges
  cmp expected.edges actual.edges
done
echo "PASS resolved Hekate imports, package identity, CPP, rename and stable diagrams"

refuse() {
  local expected=$1
  shift
  local status=0
  diagram "$@" > out 2> err || status=$?
  test "$status" -eq 1
  grep -Fq -- "$expected" err || { cat err >&2; exit 1; }
  test ! -e "${!#}"
}
refuse "Capture does not match" wire 'first path/modules' 'first path/captures' stale
mv 'first path/captures/Hekate.Clock.json' clock.json
refuse "Capture files differ from inventory" default 'first path/modules' 'first path/captures' missing
mv clock.json 'first path/captures/Hekate.Clock.json'
jq '.unit = "different-unit"' 'first path/captures/Hekate.Clock.json' > forged.json
mv forged.json 'first path/captures/Hekate.Clock.json'
refuse "Capture does not match" default 'first path/modules' 'first path/captures' wrong-unit
echo "PASS stale configuration, missing capture and mismatched unit are refused"

if [[ -n "$output" ]]; then
  mkdir "$output"
  cp -R default wire renamed "$output/"
fi
