#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'
tool=$(realpath -e -- "$1")
output=$2
here=$(cd -P -- "$(dirname "$0")" && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT

replay() (
  local demo=$1 stem=$2
  mkdir "$scratch/$demo"
  cd "$scratch/$demo"
  mkdir -p 'design sources' 'build docs/generated bundle'
  local destination='build docs/generated bundle'
  printf '%s\n' "$demo" > 'design sources/fixture title.txt'
  printf '%s\n' 'reviewed image bytes' > "$destination/reviewed.png"
  printf 'stale guide\n' > "$destination/guide.md"

  recipe() {
    jq -n --arg generator "$here/Generate.hs" --arg stem "$stem" --arg mode "$1" --arg destination "$destination" '
      {schema:1,workingDirectory:"design sources",destination:$destination,executable:"runghc",
       arguments:[$generator,$stem,$mode,"argument with spaces"],
       outputs:[($stem+".tui.yaml"),($stem+".scxml"),"guide.md","bindings.json"]}' > recipe.json
  }
  refuse() {
    if "$tool" "$1" recipe.json > refusal.log 2>&1; then exit 1; fi
    grep -Fq "$2" refusal.log
  }
  cp -R "$destination" original
  recipe normal
  refuse check '"guide.md" DigestMismatch'
  grep -Fq '"bindings.json" Missing' refusal.log
  diff -r original "$destination"

  for mode in extra fail missing; do
    recipe "$mode"
    case $mode in
      extra) expected='"unexpected.txt" Unlisted' ;;
      fail) expected='Generator exited with status 1' ;;
      missing) expected='"bindings.json" Missing' ;;
    esac
    refuse check "$expected"
    refuse update "$expected"
    diff -r original "$destination"
  done
  recipe normal
  "$tool" update recipe.json
  "$tool" check recipe.json
  cmp original/reviewed.png "$destination/reviewed.png"
  cp -R "$destination" published
  "$tool" update recipe.json
  diff -r published "$destination"
  grep -Fxq "# $demo" "$destination/guide.md"

  mv "$destination/guide.md" displaced.md
  ln -s "$PWD/displaced.md" "$destination/guide.md"
  refuse update '"guide.md" UnexpectedType'
  test -L "$destination/guide.md"
  cmp displaced.md published/guide.md
  test -z "$(find 'build docs' -name '.artifact-publication*' -print)"
  if [[ -n "$output" ]]; then cp -R published "$output/$demo"; fi
  printf 'PASS %s drift, extra output, failed generation and repeatable publication\n' "$demo"
)

if [[ -n "$output" ]]; then mkdir "$output"; fi
replay SEC-EDGAR filings
replay Ollama chat
