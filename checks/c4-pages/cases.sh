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

"$here/../c4-project/prepare.sh" "$tool" "$assets" "$PWD/members"
"$tool" compose "$here/../diagram-composition/pins.json" members "$assets" dependencies
"$tool" compose-c4 "$here/../c4-project/pins.json" members "$assets" c4
printf 'PRIVATE_C4_FIXTURE_SENTINEL\n' > c4/private-notes.txt
cat > public.json <<'EOF'
{"schema":1,"repository":"diagram-fixture/project","revision":"1111111111111111111111111111111111111111","repositoryVisibility":"public","sitePublic":true,"publicMembers":{"black-belt-badger/hekate":true,"diagram-fixture/cli":true,"diagram-fixture/tui":true}}
EOF
pack() {
  "$tool" pages dependencies "$1" "$assets" "$2" --c4 "$3"
}
pack public.json site c4
pack public.json repeated c4
diff -r site repeated
grep -Fq 'href="c4/"' site/index.html
grep -Fq 'src="scenarios/cli/c4-dynamic.svg"' site/c4/index.html
grep -Fq 'src="scenarios/tui/c4-dynamic.svg"' site/c4/index.html
cmp c4/evidence.json site/c4/evidence.json
for label in cli tui; do
  for file in evidence.json render.json c4-dynamic.svg; do
    cmp "c4/scenarios/$label/$file" "site/c4/scenarios/$label/$file"
  done
  hash=$(sha256sum "site/c4/scenarios/$label/c4-dynamic.svg" | cut -d' ' -f1)
  jq -e --arg label "$label" --arg hash "$hash" '.c4.scenarios[] | select(.name==$label) | .svgSha256==$hash' site/publication.json > /dev/null
done
if find site -type f | grep -Eq 'private-notes|\.puml$'; then exit 1; fi
if grep -rFq PRIVATE_C4_FIXTURE_SENTINEL site; then exit 1; fi
echo "PASS C4 Pages keeps separate public scenarios and a digest manifest with a fixed set of files"

jq --slurpfile skip "$here/../c4-project/skipped.json" '.scenarios=[$skip[0]]' "$here/../c4-project/pins.json" > skipped.json
"$tool" compose-c4 skipped.json members "$assets" skipped
pack public.json skipped-site skipped
jq -e '.c4.scenarios == [{name:"cli",evidenceSha256:.c4.scenarios[0].evidenceSha256,svgSha256:null}]' \
  skipped-site/publication.json > /dev/null
test -f skipped-site/c4/scenarios/cli/evidence.json
test ! -e skipped-site/c4/scenarios/cli/c4-dynamic.svg

# This models a private app that uses public Hekate libraries.
jq '.scenarios |= map(if .build.name=="tui" then .build.name="private-tui" |
    .build.repository="diagram-fixture/private-app" | .runtime.repository="diagram-fixture/private-app" else . end)' \
  "$here/../c4-project/pins.json" > private-catalog.json
"$tool" compose-c4 private-catalog.json members "$assets" private
jq '.repository = "diagram-fixture/private-app" | .repositoryVisibility = "private"' public.json > incompatible.json
jq '.sitePublic=false' incompatible.json > private.json
refuse() {
  local expected=$1 receipt=$2 bundle=$3
  if pack "$receipt" refused "$bundle" > refusal.log 2>&1; then exit 1; fi
  grep -Fxq "$expected" refusal.log
  test ! -e refused
}
refuse "A C4 member publication is outside the Pages audience" public.json private
refuse "Pages visibility does not match the project repository" incompatible.json private
pack private.json private-site private
grep -Fq private-tui private-site/c4/index.html
if grep -rEq 'private-app|private-tui' site; then exit 1; fi
jq '.repository="diagram-fixture/other-private"' private.json > other-private.json
refuse "A C4 member publication is outside the Pages audience" other-private.json private

jq '(.scenarios[0].libraries[0].repository)="diagram-fixture/private-library"' \
  c4/evidence.json > foreign.json
cp -R c4 foreign
mv foreign.json foreign/evidence.json
refuse "A C4 member publication is outside the Pages audience" public.json foreign
refuse "A C4 member publication is outside the Pages audience" private.json foreign

printf 'changed SVG\n' >> c4/scenarios/cli/c4-dynamic.svg
refuse "C4 Pages render pin mismatch for cli" public.json c4
echo "PASS C4 Pages refuses private audience mismatches and SVG edits, and retains skipped-run evidence"

if [[ -n $output ]]; then
  mkdir "$output"
  cp -R site "$output/public-site"
fi
