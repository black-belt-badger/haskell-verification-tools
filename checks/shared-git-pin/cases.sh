#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'
tool=$(realpath -e -- "$1")
output=$2
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT

replay() (
  local demo=$1
  local repo=black-belt-badger/tui-mockup-kit
  local npm="@$repo"
  local revision=81463a64288412545d6070285c04537e13c10de5
  local old=0deeeaf97ef59f77166b5af741c8118294be55ed
  local git="https://github.com/$repo.git"
  local tar="https://codeload.github.com/$repo/tar.gz/$revision"
  mkdir -p "$scratch/$demo/mockup"
  cd "$scratch/$demo"
  cat > stack.yaml <<EOF
extra-deps:
  - git: $git
    commit: $revision
    subdirs: [., brick]
  - example-1.0.0
EOF
  printf 'packages:\n' > stack.yaml.lock
  for directory in . brick; do
    cat >> stack.yaml.lock <<EOF
- completed: {git: "$git", commit: "$revision", subdir: "$directory", version: "0.1.3.0"}
  original: {git: "$git", commit: "$revision", subdir: "$directory"}
EOF
  done
  jq -n --arg npm "$npm" --arg tar "$tar" '{dependencies:{($npm):$tar}}' > mockup/package.json
  jq -n --arg npm "$npm" --arg tar "$tar" '
    {lockfileVersion:3,packages:{"":{dependencies:{($npm):$tar}},("node_modules/"+$npm):{resolved:$tar}}}' \
    > mockup/package-lock.json
  cp stack.yaml.lock original-stack.lock
  cp mockup/package.json original.json
  cp mockup/package-lock.json original-npm.lock
  check() { "$tool" "$repo" "$npm" stack.yaml stack.yaml.lock mockup/package.json mockup/package-lock.json; }
  refuse() {
    if check > diagnostic.log 2>&1; then exit 1; fi
    grep -Fq "$1" diagnostic.log
  }
  check > passed.txt
  cmp stack.yaml.lock original-stack.lock
  cmp mockup/package.json original.json
  cmp mockup/package-lock.json original-npm.lock

  sed "s/$revision/$old/g" original.json > mockup/package.json
  sed "s/$revision/$old/g" original-npm.lock > mockup/package-lock.json
  refuse "mockup/package.json dependencies[$npm]: expected $revision"
  cp original.json mockup/package.json
  refuse "mockup/package-lock.json packages[\"\"].dependencies[$npm]: expected $revision"
  cp original-npm.lock mockup/package-lock.json

  sed "0,/$revision/s//$old/" original-stack.lock > stack.yaml.lock
  refuse 'stack.yaml.lock packages[0].completed.commit:'
  sed '0,/black-belt-badger/s//another-owner/' original-stack.lock > stack.yaml.lock
  refuse 'stack.yaml.lock packages[0].completed.git: repository conflicts'
  head -3 original-stack.lock > stack.yaml.lock
  refuse 'stack.yaml.lock packages: missing or ambiguous Git lock subdirs'
  { cat original-stack.lock; sed -n '2,3p' original-stack.lock; } > stack.yaml.lock
  refuse 'stack.yaml.lock packages: missing or ambiguous Git lock subdirs'
  cp original-stack.lock stack.yaml.lock

  sed "s/$revision/main/" original.json > mockup/package.json
  refuse 'expected an immutable GitHub codeload tarball'
  sed 's/black-belt-badger\/tui-mockup-kit\/tar.gz/another-owner\/tui-mockup-kit\/tar.gz/' original.json > mockup/package.json
  refuse 'repository conflicts'
  cp original.json mockup/package.json
  jq --arg key "node_modules/$npm" --arg rev "$revision" --arg old "$old" \
    '.packages[$key].resolved |= sub($rev; $old)' original-npm.lock > mockup/package-lock.json
  refuse "packages[node_modules/$npm].resolved: expected $revision"
  cp original-npm.lock mockup/package-lock.json
  check
  if [[ -n "$output" ]]; then cp passed.txt "$output/$demo.txt"; fi
  printf 'PASS %s aligned pins and independent Stack/npm drift controls\n' "$demo"
)

if [[ -n "$output" ]]; then mkdir "$output"; fi
replay SEC-EDGAR
replay Ollama
