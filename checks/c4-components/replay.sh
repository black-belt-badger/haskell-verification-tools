#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'
unset STACK_YAML GHC_ENVIRONMENT GHC_PACKAGE_PATH
assets=$(realpath -e -- "${2:?pass a prepared renderer asset directory}")
output=${3:-}
if [[ -n "$output" ]]; then output=$(realpath -m -- "$output"); fi
root=$(cd -P -- "$(dirname "$0")/../.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
cp -R "$root/checks/c4-components/fixture" .
cp "$root/stack.yaml.lock" .

stack=(stack --system-ghc --no-install-ghc --lock-file error-on-write)
if [[ ${1:---local} == --pin ]]; then
  revision=$(git -C "$root" rev-parse HEAD)
  sed 's/^packages: .*/packages: [fixture]/' "$root/stack.yaml" > stack.yaml
  cat >> stack.yaml <<EOF
extra-deps:
- git: https://github.com/black-belt-badger/haskell-verification-tools.git
  commit: '$revision'
  subdirs: [archive-inventory, cabal-origin, plan-diagrams]
EOF
  stack --system-ghc --no-install-ghc build hekate-component-fixture plan-diagrams
  test "$(grep -Fxc "    commit: $revision" stack.yaml.lock)" -eq 6
  for package in archive-inventory cabal-origin plan-diagrams; do
    test "$(grep -Fxc "    subdir: $package" stack.yaml.lock)" -eq 2
  done
  diff -u <(sed -n '/^snapshots:/,$p' "$root/stack.yaml.lock") <(sed -n '/^snapshots:/,$p' stack.yaml.lock)
  install_root=--snapshot-install-root
  echo "Locked all three packages at $revision"
else
  ln -s "$root" common
  sed 's@^packages: .*@packages: [fixture, common/archive-inventory, common/cabal-origin, common/plan-diagrams]@' \
    "$root/stack.yaml" > stack.yaml
  install_root=--local-install-root
fi
"${stack[@]}" build hekate-component-fixture plan-diagrams
tool=$("${stack[@]}" path "$install_root")/bin/plan-diagrams
fixture=$("${stack[@]}" path --local-install-root)/bin/hekate-component-fixture
"${stack[@]}" exec -- timeout -k 5s 160s "$root/checks/c4-components/cases.sh" "$tool" "$fixture" "$assets" "$output"
