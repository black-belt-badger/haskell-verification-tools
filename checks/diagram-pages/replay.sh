#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'
unset STACK_YAML GHC_ENVIRONMENT GHC_PACKAGE_PATH
assets=$(realpath -e -- "${2:?pass a prepared renderer asset directory}")
output=${3:-}
public_bundle=${4:-}
if [[ -n "$public_bundle" ]]; then public_bundle=$(realpath -e -- "$public_bundle"); fi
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
  subdirs: [archive-inventory, cabal-origin, plan-diagrams]
EOF
  stack --system-ghc --no-install-ghc build plan-diagrams
  test "$(grep -Fxc "    commit: $revision" stack.yaml.lock)" -eq 6
  echo "Locked all three packages at $revision"
  for package in archive-inventory cabal-origin plan-diagrams; do
    test "$(grep -Fxc "    subdir: $package" stack.yaml.lock)" -eq 2
  done
  diff -u <(sed -n '/^snapshots:/,$p' "$root/stack.yaml.lock") <(sed -n '/^snapshots:/,$p' stack.yaml.lock)
  install_root=--snapshot-install-root
else
  stack+=(--stack-yaml "$root/stack.yaml")
  install_root=--local-install-root
fi
"${stack[@]}" build plan-diagrams
binary=$("${stack[@]}" path "$install_root")/bin/plan-diagrams
"${stack[@]}" exec -- timeout -k 5s 200s "$root/checks/diagram-pages/cases.sh" "$binary" "$assets" "$output" "$public_bundle"
