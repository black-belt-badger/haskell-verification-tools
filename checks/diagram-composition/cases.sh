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

"$here/prepare.sh" "$tool" "$assets" "$PWD/member artifacts"
cp -R 'member artifacts' 'relocated artifacts'
jq '.members |= reverse' "$here/pins.json" > reversed.json
"$tool" compose "$here/pins.json" 'member artifacts' "$assets" full
"$tool" compose reversed.json 'relocated artifacts' "$assets" repeated
diff -r full repeated
jq -e '
  [.roots[].input.name] == ["cli","hekate-client","hekate-shared","tui"] and
  (.nodes | length) == 5 and (.directEdges | length) == 5 and
  ([.nodes[] | select(.identity.package == "hekate-client")][0] |
    ([.observedIn[].rootView] | sort) == ["cli","hekate-client","tui"] and
    ([.observedIn[].unit] | unique | length) == 2) and
  (. as $g | [.directEdges[] as $e |
     ($g.nodes[] | select(.id == $e.from) | .identity.package) as $from |
     ($g.nodes[] | select(.id == $e.to) | .identity.package) as $to |
     [$from,$to]
  ] | sort) == [["hekate-cli","hekate-client"],["hekate-client","base"],["hekate-client","hekate-shared"],
                ["hekate-shared","base"],["hekate-tui","hekate-client"]]
' full/evidence.json > /dev/null
grep -Fq '[cli](https://github.com/diagram-fixture/cli/blob/' full/targets.md
grep -Fq '[tui](https://github.com/diagram-fixture/tui/blob/' full/targets.md
test -s full/dependencies.svg
echo "PASS pinned Hekate libraries deduplicate across distinct CLI and TUI roots"

mkdir -p 'project owner/derived/repo'
printf 'member docs\n' > 'project owner/derived/repo/notes.txt'
published='project owner/derived/project/diagrams'
publish() {
  "$tool" compose "$1" 'project owner' "$2" 'member artifacts' "$assets"
}
publish --write "$here/pins.json"
publish --check "$here/pins.json"
printf 'hand edit\n' >> "$published/dependencies.puml"
if publish --check "$here/pins.json" > drift.log 2>&1; then exit 1; fi
grep -Fxq 'changed dependencies.puml' drift.log

jq '.members |= map(select(.name != "tui"))' "$here/pins.json" > reduced.json
tui=$(jq -er '.roots[] | select(.input.name == "tui") | .node' full/evidence.json)
publish --write reduced.json
publish --check reduced.json
grep -Fxq 'member docs' 'project owner/derived/repo/notes.txt'
jq -e --arg tui "$tui" 'all(.nodes[]; .id != $tui) and all(.roots[]; .input.name != "tui")' "$published/evidence.json" > /dev/null
diff -u \
  <(jq -S --arg tui "$tui" '[.directEdges[] | select(.from != $tui) | del(.observedIn)]' full/evidence.json) \
  <(jq -S '[.directEdges[] | del(.observedIn)]' "$published/evidence.json")
if grep -Fq '[tui]' "$published/targets.md"; then exit 1; fi
echo "PASS project check detects hand edits and removing TUI removes only its relationship"

# Substituting newer material without advancing the pin must fail.
cp -R 'member artifacts/tui' original-tui
cp 'member artifacts/tui-next/index.json' 'member artifacts/tui/index.json'
if "$tool" compose "$here/pins.json" 'member artifacts' "$assets" refused > pin.log 2>&1; then exit 1; fi
grep -Fxq 'Manifest pin mismatch for tui' pin.log
test ! -e refused
cp original-tui/index.json 'member artifacts/tui/index.json'
printf ' ' >> 'member artifacts/tui/hekate-tui/evidence.json'
if "$tool" compose "$here/pins.json" 'member artifacts' "$assets" refused > evidence.log 2>&1; then exit 1; fi
grep -Fxq 'Evidence digest mismatch for tui' evidence.log
test ! -e refused
jq --slurpfile next "$here/tui-next.json" '.members |= map(if .name == "tui" then $next[0] else . end)' \
  "$here/pins.json" > advanced.json
"$tool" compose advanced.json 'member artifacts' "$assets" advanced
jq -e '
  [.nodes[] | select(.identity.package == "hekate-client") | .identity.source.revision] | sort |
  . == ["dddddddddddddddddddddddddddddddddddddddd","f5d91574049de275b1016fc0dad6134c081a8ef3"]
' advanced/evidence.json > /dev/null
echo "PASS unpinned manifests and edited evidence fail and an advanced pin preserves both library revisions"

if [[ -n $output ]]; then
  mkdir "$output"
  cp -R full advanced "$output/"
  cp -R "$published" "$output/reduced"
  cp drift.log pin.log evidence.log "$output/"
fi
