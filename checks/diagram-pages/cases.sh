#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'
tool=$(realpath -e -- "$1")
assets=$2
output=$3
public_bundle=$4
here=$(cd -P -- "$(dirname "$0")" && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"

"$here/../diagram-composition/prepare.sh" "$tool" "$assets" "$PWD/members"
if [[ -z $public_bundle ]]; then
  "$tool" compose "$here/../diagram-composition/pins.json" members "$assets" public-bundle
else
  cp -R "$public_bundle" public-bundle
fi
printf 'PRIVATE-FIXTURE-SENTINEL\n' > public-bundle/local-notes.txt
cat > public.json <<'EOF'
{"schema":1,"repository":"diagram-fixture/project","revision":"1111111111111111111111111111111111111111","repositoryVisibility":"public","sitePublic":true,"publicMembers":{"black-belt-badger/hekate":true,"diagram-fixture/cli":true,"diagram-fixture/tui":true}}
EOF
"$tool" pages public-bundle public.json "$assets" site
"$tool" pages public-bundle public.json "$assets" repeated
diff -r site repeated
printf '%s\n' dependencies.svg evidence.json index.html publication.json render.json > expected
find site -maxdepth 1 -type f -printf '%f\n' | LC_ALL=C sort > actual
cmp expected actual
if grep -rFq 'PRIVATE-FIXTURE-SENTINEL' site; then exit 1; fi
grep -Fq 'https://github.com/diagram-fixture/cli/blob/' site/index.html
cmp public-bundle/dependencies.svg site/dependencies.svg
jq -e --arg sha "$(sha256sum site/dependencies.svg | cut -d' ' -f1)" '.svgSha256 == $sha and .revision == ("1" * 40)' \
  site/publication.json > /dev/null
echo "PASS public Pages staging is repeatable and contains only the generated project files"

# Model a separate private application publication using the same
# public libraries, with a private TUI root owned by the application.
jq '.members |= map(if .name == "tui" then .repository = "diagram-fixture/private-app" | .name = "private-tui" else . end)' \
  "$here/../diagram-composition/pins.json" > private-catalog.json
"$tool" compose private-catalog.json members "$assets" private-bundle
jq '.repository = "diagram-fixture/private-app" | .repositoryVisibility = "private"' public.json > incompatible.json
jq '.sitePublic = false' incompatible.json > private.json
refuse() {
  local expected=$1
  shift
  if "$tool" pages "$@" "$assets" refused > refusal.log 2>&1; then exit 1; fi
  grep -Fxq "$expected" refusal.log
  test ! -e refused
}
refuse "A member publication is outside the Pages audience" private-bundle public.json
refuse "Pages visibility does not match the project repository" private-bundle incompatible.json
"$tool" pages private-bundle private.json "$assets" private-site
grep -Fq 'diagram-fixture/private-app' private-site/index.html
if grep -rFq 'diagram-fixture/private-app' site; then exit 1; fi
jq '.repository = "diagram-fixture/other-private"' private.json > other-private.json
refuse "A member publication is outside the Pages audience" private-bundle other-private.json

printf 'changed SVG\n' >> public-bundle/dependencies.svg
refuse "Pages bundle differs from its pinned offline render" public-bundle public.json
echo "PASS private audience boundaries and edited SVG refusal"

if [[ -n $output ]]; then
  mkdir "$output"
  cp -R site "$output/public-site"
fi
