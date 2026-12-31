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
jq '.libraries |= reverse | .scenarios |= reverse' "$here/pins.json" > reversed.json
"$tool" compose-c4 "$here/pins.json" 'member artifacts' "$assets" baseline
"$tool" compose-c4 reversed.json 'relocated artifacts' "$assets" repeated
diff -r baseline repeated
old=f5d91574049de275b1016fc0dad6134c081a8ef3
new=dddddddddddddddddddddddddddddddddddddddd
jq -e --arg rev "$old" '
  .scope=="separate-test-runs" and [.scenarios[].name]==["cli","tui"] and
  [.scenarios[].run]==["cli-run","tui-run"] and
  all(.scenarios[]; (.libraries | length)==2 and all(.libraries[]; .sourceRevision==$rev)) and
  (has("relationships") | not)' baseline/evidence.json > /dev/null
for name in cli tui; do
  cmp "baseline/scenarios/$name/evidence.json" "member artifacts/$name-run/runtime/evidence.json"
  test -s "baseline/scenarios/$name/c4-dynamic.svg"
done
grep -Fq 'notifications/initialized' baseline/scenarios/cli/c4-dynamic.puml
grep -Fq 'server/discover' baseline/scenarios/tui/c4-dynamic.puml
echo "PASS separate CLI and TUI runs retain the same library pins without a combined runtime graph"

jq --slurpfile next "$here/advanced.json" '.scenarios[1]=$next[0].scenario' "$here/pins.json" > unpinned.json
"$tool" compose-c4 unpinned.json 'member artifacts' "$assets" missing
jq -e '.scenarios[1] | .libraries==[] and ([.libraryOmissions[].reason] | unique)==["no-matching-library-publication"]' \
  missing/evidence.json > /dev/null
jq --slurpfile next "$here/advanced.json" '.scenarios[1]=$next[0].scenario | .libraries += $next[0].libraries' \
  "$here/pins.json" > advanced.json
"$tool" compose-c4 advanced.json 'member artifacts' "$assets" advanced
diff -r baseline/scenarios/cli advanced/scenarios/cli
diff -u <(jq -S '.scenarios[0]' baseline/evidence.json) <(jq -S '.scenarios[0]' advanced/evidence.json)
jq -e --arg rev "$new" '.scenarios[1] | .run=="tui-next-run" and
  (.libraries | length)==2 and all(.libraries[]; .sourceRevision==$rev)' advanced/evidence.json > /dev/null
echo "PASS advancing TUI library pins changes only the TUI scenario; missing exact library evidence is reported"

mkdir -p 'project owner/derived/project/diagrams'
printf 'structural project views\n' > 'project owner/derived/project/diagrams/keep'
publish() {
  "$tool" compose-c4 "$1" 'project owner' "$2" 'member artifacts' "$assets"
}
publish --write "$here/pins.json"
publish --check "$here/pins.json"
printf 'edited\n' >> 'project owner/derived/project/c4/index.md'
if publish --check "$here/pins.json" > drift.log 2>&1; then exit 1; fi
grep -Fxq 'changed index.md' drift.log

jq --slurpfile skip "$here/skipped.json" '.scenarios=[ $skip[0] ]' "$here/pins.json" > skipped.json
publish --write skipped.json
publish --check skipped.json
published='project owner/derived/project/c4'
test ! -e "$published/scenarios/tui"
test ! -e "$published/scenarios/cli/c4-dynamic.svg"
jq -e '.omissions[0].reason=="test-skipped"' "$published/scenarios/cli/evidence.json" > /dev/null
grep -Fxq 'structural project views' 'project owner/derived/project/diagrams/keep'
echo "PASS C4 project publication detects drift and removes stale or skipped run views"

refuse() {
  local expected=$1 catalog=$2
  if "$tool" compose-c4 "$catalog" 'member artifacts' "$assets" refused > refusal.log 2>&1; then exit 1; fi
  grep -Fq "$expected" refusal.log
  test ! -e refused
}
jq '.scenarios[0].run = "other-run"' "$here/pins.json" > mismatch.json
refuse "C4 run, track or build pin mismatch" mismatch.json
path='member artifacts/cli-run/runtime'
sed -i '/^Rel(.*7\. reply/d' "$path/c4-dynamic.puml"
refuse "C4 render pin mismatch" "$here/pins.json"
cp 'relocated artifacts/cli-run/runtime/c4-dynamic.puml' "$path/"
jq '.buildEvidenceSha256 = ("0" * 64)' "$path/evidence.json" > edited.json
mv edited.json "$path/evidence.json"
refuse "Evidence digest mismatch" "$here/pins.json"
hash=$(sha256sum "$path/evidence.json" | cut -d' ' -f1)
jq --arg hash "$hash" '.views[0].evidenceSha256=$hash' 'member artifacts/cli-run/index.json' > index.json
mv index.json 'member artifacts/cli-run/index.json'
refuse "Manifest pin mismatch" "$here/pins.json"
hash=$(sha256sum 'member artifacts/cli-run/index.json' | cut -d' ' -f1)
jq --arg hash "$hash" '.scenarios[0].runtime.manifestSha256=$hash' "$here/pins.json" > repinned.json
refuse "C4 run, track or build pin mismatch" repinned.json
echo "PASS altered runtime diagrams, manifests, evidence and mismatched build identities are refused"

if [[ -n $output ]]; then
  mkdir "$output"
  cp -R baseline advanced "$output/"
  cp -R "$published" "$output/omitted"
fi
