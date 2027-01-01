#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'
tool=$(realpath -e -- "$1")
output=$2
here=$(cd -P -- "$(dirname "$0")" && pwd)
root=$(cd -P -- "$here/../.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT

replay() (
  local policy=$1 stem=$2 package="$1-brick-fixture"
  local top="$package-0.1.0.0" executable="$package-generate"
  mkdir "$scratch/$policy"
  cd "$scratch/$policy"
  mkdir -p 'source input/docs/generated' 'archive output'
  local archive="$PWD/archive output/$top.tar.gz"
  cp "$here/../artifact-generation/Generate.hs" 'source input/Main.hs'
  sed 's/^packages: .*/packages: [.]/' "$root/stack.yaml" > 'source input/stack.yaml'
  cp "$root/stack.yaml.lock" 'source input/stack.yaml.lock'
  printf '#!/bin/sh\nexit 0\n' > 'source input/play'
  chmod +x 'source input/play'
  printf '%s\n' "$policy" > 'source input/fixture title.txt'
  cat > "source input/$package.cabal" <<EOF
cabal-version: 2.4
name: $package
version: 0.1.0.0
synopsis: Bounded fixture for source archive regeneration
category: Testing
maintainer: fixture@example.invalid
license: BSD-3-Clause
build-type: Simple
extra-source-files:
    stack.yaml
    stack.yaml.lock
    play
    "fixture title.txt"
    docs/generated/$stem.tui.yaml
    docs/generated/$stem.scxml
    docs/generated/guide.md
    docs/generated/bindings.json

executable $executable
  main-is: Main.hs
  default-language: Haskell2010
  build-depends: base >= 4.20 && < 4.21, filepath >= 1.5 && < 1.6
EOF
  (
    cd 'source input'
    runghc Main.hs "$stem" normal 'argument with spaces' docs/generated
    stack --system-ghc --no-install-ghc --lock-file error-on-write sdist --tar-dir "$(dirname "$archive")"
  )
  jq -n --arg executable "$executable" --arg stem "$stem" '
    {schema:1,workingDirectory:".",destination:"docs/generated",executable:"stack",
     arguments:["exec",$executable,"--",$stem,"normal","argument with spaces"],
     outputs:[($stem+".tui.yaml"),($stem+".scxml"),"guide.md","bindings.json"]}' > recipe.json
  verify() {
    "$tool" check-sdist "$1" "$package" recipe.json
  }
  verify "$archive" > valid.log 2>&1 || { cat valid.log >&2; exit 1; }
  refuse() {
    local check=$1 expected=$2
    if verify "$PWD/$check.tar.gz" > "$check.log" 2>&1; then exit 1; fi
    grep -Fq "$expected" "$check.log"
  }
  mkdir extracted
  tar -xzf "$archive" -C extracted
  local members="extracted/$top/docs/generated"
  mv "$members/bindings.json" held.json
  tar --format=ustar -czf missing.tar.gz -C extracted "$top"
  refuse missing 'missing regular member "docs/generated/bindings.json"'
  if grep -Fq 'Configuring' missing.log; then exit 1; fi
  mv held.json "$members/bindings.json"

  printf 'stale archived guide\n' >> "$members/guide.md"
  tar --format=ustar -czf drift.tar.gz -C extracted "$top"
  refuse drift '"docs/generated/guide.md" DigestMismatch'
  cp 'source input/docs/generated/guide.md' "$members/"

  printf '\nnot valid Haskell @@@\n' >> "extracted/$top/Main.hs"
  tar --format=ustar -czf broken.tar.gz -C extracted "$top"
  refuse broken "packaged build for $package:exe:$executable exited"
  grep -Fq 'Main.hs' broken.log
  if [[ -n "$output" ]]; then
    cp -R 'source input/docs/generated' "$output/$policy"
  fi
  printf 'PASS %s Stack sdist reproduced; missing inventory, drift and unbuildable source rejected\n' "$policy"
)

if [[ -n "$output" ]]; then mkdir "$output"; fi
replay sec-edgar filings
replay ollama chat
