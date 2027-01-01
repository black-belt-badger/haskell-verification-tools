#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'
unset STACK_YAML GHC_ENVIRONMENT GHC_PACKAGE_PATH
root=$(cd -P -- "$(dirname "$0")/../.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
cp -R "$root/checks/peer-coordination/fixture" .
cp "$root/stack.yaml.lock" .

stack=(stack --system-ghc --no-install-ghc --lock-file error-on-write)
if [[ ${1:---local} == --pin ]]; then
  revision=$(git -C "$root" rev-parse HEAD)
  sed 's/^packages: .*/packages: [fixture]/' "$root/stack.yaml" > stack.yaml
  cat >> stack.yaml <<EOF
extra-deps:
- git: https://github.com/black-belt-badger/haskell-verification-tools.git
  commit: '$revision'
  subdirs: [interactive-process]
EOF
  stack --system-ghc --no-install-ghc build peer-coordination
  test "$(grep -Fxc "    commit: $revision" stack.yaml.lock)" -eq 2
  test "$(grep -Fxc "    subdir: interactive-process" stack.yaml.lock)" -eq 2
  diff -u <(sed -n '/^snapshots:/,$p' "$root/stack.yaml.lock") <(sed -n '/^snapshots:/,$p' stack.yaml.lock)
  echo "Locked interactive-process at $revision"
else
  ln -s "$root" common
  sed 's@^packages: .*@packages: [fixture, common/interactive-process]@' "$root/stack.yaml" > stack.yaml
fi
"${stack[@]}" build peer-coordination
fixture=$("${stack[@]}" path --local-install-root)/bin/peer-coordination
timeout -k 5s 30s "$fixture"
