#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'
unset STACK_YAML GHC_ENVIRONMENT GHC_PACKAGE_PATH
assets=$(realpath -e -- "${2:?pass a prepared renderer asset directory}")
output=${3:-}
plans=${4:-}
modules=${5:-}
if [[ -n "$plans" ]]; then plans=$(realpath -e -- "$plans"); fi
if [[ -n "$modules" ]]; then modules=$(realpath -e -- "$modules"); fi
if [[ -n "$output" ]]; then output=$(realpath -m -- "$output"); fi
root=$(cd -P -- "$(dirname "$0")/../.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"

stack=(stack --system-ghc --no-install-ghc --lock-file error-on-write)
if [[ ${1:---local} == --pin ]]; then
  revision=$(git -C "$root" rev-parse HEAD)
  sed 's/^packages: .*/packages: []/' "$root/stack.yaml" > stack.yaml
  cp "$root/stack.yaml.lock" .
  cat >> stack.yaml <<EOF
extra-deps:
- git: https://github.com/black-belt-badger/haskell-verification-tools.git
  commit: '$revision'
  subdirs: [archive-inventory, cabal-origin, plan-diagrams, module-import-evidence]
EOF
  stack --system-ghc --no-install-ghc build plan-diagrams module-import-evidence
  test "$(grep -Fxc "    commit: $revision" stack.yaml.lock)" -eq 8
  echo "Locked all four packages at $revision"
  for package in archive-inventory cabal-origin plan-diagrams module-import-evidence; do
    test "$(grep -Fxc "    subdir: $package" stack.yaml.lock)" -eq 2
  done
  diff -u <(sed -n '/^snapshots:/,$p' "$root/stack.yaml.lock") <(sed -n '/^snapshots:/,$p' stack.yaml.lock)
  install_root=--snapshot-install-root
else
  stack+=(--stack-yaml "$root/stack.yaml")
  install_root=--local-install-root
fi
"${stack[@]}" build plan-diagrams module-import-evidence
binary=$("${stack[@]}" path "$install_root")/bin/plan-diagrams
"${stack[@]}" exec -- timeout -k 5s 200s "$root/checks/diagram-svg/cases.sh" "$binary" "$assets" "$output" "$plans" "$modules"
