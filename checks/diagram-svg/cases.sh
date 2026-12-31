#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'
tool=$(realpath -e -- "$1")
assets=$(realpath -e -- "$2")
output=${3:-}
plans=${4:-}
modules=${5:-}
here=$(cd -P -- "$(dirname "$0")" && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"

if [[ -z "$plans" || -z "$modules" ]]; then
  "$here/../plan-diagrams/cases.sh" "$tool" "$scratch/plans"
  "$here/../module-diagrams/cases.sh" "$tool" "$scratch/modules"
  plans="$scratch/plans"
  modules="$scratch/modules"
fi
mkdir rendered 'another checkout'

render() {
  timeout -k 2s 25s "$tool" render "$1" "$2" "$3"
}
for spec in client tests-on default wire renamed; do
  case "$spec" in
    client|tests-on) input="$plans/$spec"; stem=dependencies ;;
    *) input="$modules/$spec"; stem=modules ;;
  esac
  render "$assets" "$input" "rendered/$spec"
  svg="rendered/$spec/$stem.svg"
  grep -Fq 'font-family="DejaVu Sans"' "$svg"
  if grep -Fq -e "$scratch" -e 'SRC=[' "$svg"; then exit 1; fi
  cmp "$input/evidence.json" "rendered/$spec/evidence.json"
  cmp "$input/$stem.puml" "rendered/$spec/$stem.puml"
  digest=$(sha256sum "$svg")
  jq -e --arg digest "${digest%% *}" '.svgSha256 == $digest and .layout == "smetana" and (.fonts | length == 4)' \
    "rendered/$spec/render.json" > /dev/null
done
cp -R "$plans/client" "$modules/default" 'another checkout/'
for name in client default; do
  (
    cd 'another checkout'
    LC_ALL=C TZ=Pacific/Auckland render "$assets" "$name" "$name-svg"
  )
  diff -ru "rendered/$name" "another checkout/$name-svg"
done
grep -Fq 'warp 3.4.22' rendered/tests-on/dependencies.svg
grep -Fq 'Hekate.RenamedProbe' rendered/renamed/modules.svg
if cmp -s rendered/default/modules.svg rendered/wire/modules.svg; then exit 1; fi
echo "PASS five Hekate SVGs, input digests and byte-identical replay under different paths, locale and zone"

refuse() {
  local expected=$1
  shift
  local status=0
  render "$@" > out 2> err || status=$?
  test "$status" -eq 1
  grep -Fq -- "$expected" err || { cat err >&2; exit 1; }
  test ! -e "${!#}"
}
cp -R "$plans/client" unsupported
sed -i '2i!include unexpected.puml' unsupported/dependencies.puml
refuse 'Unsupported PlantUML input' "$assets" unsupported included
mkdir corrupt
printf 'invalid jar\n' > corrupt/plantuml.jar
refuse 'Renderer asset SHA-256 mismatch' corrupt "$plans/client" bad-asset
mkdir fake-bin
cat > fake-bin/java <<'SH'
#!/bin/sh
if [ "$1" = -version ]; then
  echo 'openjdk version "21.0.1"' >&2
  exit 0
fi
echo 'fixture renderer refusal' >&2
exit 37
SH
chmod +x fake-bin/java
PATH="$PWD/fake-bin:$PATH" refuse 'PlantUML failed ExitFailure 37: fixture renderer refusal' "$assets" "$plans/client" failed-render
echo "PASS unsupported directive, corrupt asset and renderer failure leave no output"

if [[ -n "$output" ]]; then
  mkdir "$output"
  cp -R rendered/. "$output/"
fi
