#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'
unset STACK_YAML GHC_ENVIRONMENT GHC_PACKAGE_PATH
root=$(cd -P -- "$(dirname "$0")/../../.." && pwd)
inputs=$(realpath -e -- "${1:?pass the prepared fixture directory}")
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"

stack=(stack --system-ghc --no-install-ghc --lock-file error-on-write)
if [[ ${2:---local} == --pin ]]; then
  revision=$(git -C "$root" rev-parse HEAD)
  sed 's/^packages: .*/packages: []/' "$root/stack.yaml" > stack.yaml
  cp "$root/stack.yaml.lock" .
  cat >> stack.yaml <<EOF
extra-deps:
- git: https://github.com/black-belt-badger/haskell-verification-tools.git
  commit: '$revision'
  subdirs: [haddock-bundles]
EOF
  stack --system-ghc --no-install-ghc ls dependencies > dependencies
  grep -Fx "    commit: $revision" stack.yaml.lock
  grep -Fx '    subdir: haddock-bundles' stack.yaml.lock
  diff -u <(sed -n '/^snapshots:/,$p' "$root/stack.yaml.lock") <(sed -n '/^snapshots:/,$p' stack.yaml.lock)
else
  stack+=(--stack-yaml "$root/stack.yaml")
fi
"${stack[@]}" build haddock-bundles --copy-bins --local-bin-path "$scratch/bin"
timeout -k 2s 40s "$root/checks/haddock/coverage/cases.sh" "$scratch/bin/haddock-bundles" "$inputs"
