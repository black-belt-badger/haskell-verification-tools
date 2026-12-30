#!/usr/bin/env bash
# Node is used only for the independent, locked reference compiler.
set -euo pipefail
unset STACK_YAML GHC_ENVIRONMENT GHC_PACKAGE_PATH
root=$(cd -P -- "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d -t quint-typecheck.XXXXXXXX)
work=$(cd -P -- "$work" && pwd)
trap 'rm -rf -- "$work"' EXIT
if (( $# == 1 )); then
  tool=$(realpath -- "$1")
elif (( $# == 0 )); then
  (cd "$root/quint-tlc" && cabal sdist --ignore-project \
    --builddir="$work/build" --output-directory="$work")
  cd "$work"
  tar -xzf quint-tlc-0.1.0.0.tar.gz
  mkdir consumer
  cp "$root/checks/quint-typecheck/"{Main.hs,quint-typecheck.cabal} consumer/
  sed 's/^packages: .*/packages: [quint-tlc-0.1.0.0, consumer]/' "$root/stack.yaml" > stack.yaml
  cp "$root/stack.yaml.lock" .
  stack=(stack --system-ghc --no-install-ghc --lock-file error-on-write)
  "${stack[@]}" build quint-typecheck
  tool=$("${stack[@]}" path --local-install-root)/bin/quint-typecheck
else
  echo "Usage: $0 [quint-typecheck-executable]" >&2
  exit 1
fi

cd "$work"
mkdir bin tmp 'models with spaces'
cache="$work/cache\quint"
ln -s "$(command -v sha256sum)" bin/sha256sum
ln -s "$(command -v curl)" bin/curl
check() {
  timeout "${2:-420}" env -i LC_ALL="$locale" PATH="$work/bin" TMPDIR=./tmp \
    QUINT_TOOLS_DIR="$cache" "$tool" "$1"
}
clean() {
  test -z "$(ls -A "$work/tmp")"
  test "$(ls -A "$cache")" = quint-linux-amd64
}
refuse() {
  local status=0
  check "$1" "${3:-420}" > "$work/out" 2> "$work/err" || status=$?
  if [[ $status != 1 || -s "$work/out" ]] || ! grep -Fq -- "$2" "$work/err"; then
    echo "Expected '$2' for $1 (got exit $status)" >&2
    cat "$work/err" >&2
    exit 1
  fi
  clean
}

locale=C
echo 'module Values { pure val answer = 42 }' > 'models with spaces/Values.qnt'
echo 'module Example { import Values.* from "./Values" pure val ok = answer == 42 }' > 'models with spaces/Example.qnt'
echo 'module Bad { val bad = true + 1 }' > Bad.qnt
time check 'models with spaces/Example.qnt' > cold.json
clean
jq -e '.stage == "typechecking" and .errors == [] and [.modules[].name] == ["Values","Example"]' cold.json
rm bin/curl
time check 'models with spaces/Example.qnt' > warm.json
cmp cold.json warm.json
clean
# A lossy argv conversion under the C locale used to check d.qnt instead.
echo 'module Intended { val ok = true }' > Łódź.qnt
echo 'module Wrong { val ok = true }' > d.qnt
check Łódź.qnt > unicode.json
jq -e '.modules[0].name == "Intended"' unicode.json
clean
refuse Bad.qnt "Couldn't unify int and bool"
echo 'module Imports { import Bad.* from "./Bad" }' > Imports.qnt
refuse Imports.qnt 'Bad.qnt:1:24: [QNT000]'
echo 'module Broken { val =' > Broken.qnt
refuse Broken.qnt 'no viable alternative'
refuse Missing.qnt "does not exist"
echo 'module Flag { val ok = true }' > ./-Flag.qnt
check -Flag.qnt > flag.json
jq -e '.modules[0].name == "Flag"' flag.json
clean
cp "$cache/quint-linux-amd64" verified
chmod +x verified
test "$(env -i PATH="$work/bin" ./verified --version)" = 0.35.1
printf 'damaged' > "$cache/quint-linux-amd64"
refuse 'models with spaces/Example.qnt' 'Incorrect SHA-256 for quint-linux-amd64'
rm "$cache/quint-linux-amd64"
mkfifo "$cache/quint-linux-amd64"
refuse Bad.qnt 'Expected regular cached asset' 10
mv verified "$cache/quint-linux-amd64"
echo 'PASS Quint 0.35.1 cold and offline warm imports, type error, missing input and damaged cache'

sha=b45c749f5b9c18e4f03d74bfe86180056cdfd41f
git init -q --bare hekate.git
git -C hekate.git fetch -q --depth=1 https://github.com/black-belt-badger/hekate.git "$sha"
test "$(git -C hekate.git rev-parse FETCH_HEAD)" = "$sha"
git -C hekate.git archive "$sha" docs/developer/formal/quint \
  tools/verification/quint/{package.json,package-lock.json} | tar -xf -
ref=tools/verification/quint
(cd "$ref" && npm ci --ignore-scripts --no-audit --no-fund)
quint="$ref/node_modules/.bin/quint"
test "$("$quint" --version)" = 0.35.1
echo "Reference: npm Quint 0.35.1, Node $(node --version), Hekate $sha"
models=(docs/developer/formal/quint/*.qnt)
test "${#models[@]}" = 8
mkdir invalid
for model in "${models[@]}"; do
  rm -f reference.json
  timeout 120 "$quint" typecheck --out reference.json "$model"
  for locale in C C.utf8; do
    check "$model" > actual.json
    cmp reference.json actual.json
    clean
  done
  # Require both compilers to identify a deliberate type error in each model.
  mutant="invalid/${model##*/}"
  sed '/^module .* {/a\  pure val typecheckControl = true + 1' "$model" > "$mutant"
  rm -f failure.json
  status=0
  timeout 120 "$quint" typecheck --out failure.json "$mutant" || status=$?
  test "$status" = 1
  jq -e '.stage == "typechecking" and (.errors | length) == 1' failure.json > /dev/null
  reason=$(jq -er '.errors[0].explanation | split("\n")[0]' failure.json)
  [[ $reason == *"Couldn't unify int and bool"* ]]
  refuse "$mutant" "$reason"
  echo "PASS $model C and C.utf8, type error, $(sha256sum actual.json | cut -d' ' -f1)"
done
