#!/usr/bin/env bash
# Replay #47 from a clean Stack consumer of the public Git revision.
set -euo pipefail
unset STACK_YAML GHC_ENVIRONMENT GHC_PACKAGE_PATH
plan=$(realpath -e -- "${1:?supply the Hekate joint-plan.json}")
root=$(cd -P -- "$(dirname "$0")/../../.." && pwd)
revision=$(git -C "$root" rev-parse --verify HEAD)
work=$(mktemp -d -t hekate-origin.XXXXXXXX)
trap 'rm -rf -- "$work"' EXIT
cd -P "$work"
cp "$root/checks/cabal-origin/"{hekate/Main.hs,origin-replay.cabal} .
sed 's/^packages: .*/packages: [.]/' "$root/stack.yaml" > stack.yaml
cat >> stack.yaml <<YAML
extra-deps:
- git: https://github.com/black-belt-badger/haskell-verification-tools.git
  commit: '$revision'
  subdirs: [archive-inventory, cabal-origin]
YAML
cp "$root/stack.yaml.lock" .
stack=(stack --system-ghc --no-install-ghc)
echo "Resolving archive-inventory and cabal-origin at $revision"
"${stack[@]}" ls dependencies > dependencies
diff -u <(sed -n '/^snapshots:/,$p' "$root/stack.yaml.lock") <(sed -n '/^snapshots:/,$p' stack.yaml.lock)
# Both the original and completed entries for each subdirectory must agree.
test "$(grep -Fxc "    commit: $revision" stack.yaml.lock)" -eq 4
for pkg in archive-inventory cabal-origin; do
  test "$(grep -Fxc "    subdir: $pkg" stack.yaml.lock)" -eq 2
  echo "Locked $pkg at $revision"
done
stack+=(--lock-file error-on-write)
"${stack[@]}" build origin-replay

for style in inplace local; do
  jq --arg style "$style" '(."install-plan"[] | select(."pkg-name" == "aeson")).style = $style' \
    "$plan" > "$style.json"
done
# The original package command deletes its temporary build trees.
mkdir -p "project root"/hekate-{client,server,shared} hekate-{client,server,shared}
checkout_plan() {
  jq --arg prefix "$1" '(."install-plan"[] | select(."pkg-src".type == "local")) |=
    (."pkg-src".path = ($prefix + "/" + ."pkg-name"))' "$plan"
}
checkout_plan . > relative.json
checkout_plan "$PWD/project root" > absolute.json
for target in missing wrong; do
  jq --arg target "./$target" '(."install-plan"[] | select(."pkg-name" == "hekate-client"))."pkg-src".path = $target' \
    relative.json > "$target.json"
done
ln -s ../hekate-client "project root/wrong"
"$("${stack[@]}" path --local-install-root)/bin/origin-replay"
