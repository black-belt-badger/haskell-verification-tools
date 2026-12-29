#!/usr/bin/env bash
# Build the public library from its sdist with a separate Stack consumer.
set -euo pipefail
umask 022
root=$(cd -P "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d)
work=$(cd -P -- "$work" && pwd)
trap 'rm -rf -- "$work"' EXIT
cd "$work"
# Discover the isolated consumer and fixture projects in their own directories.
unset STACK_YAML
stack=(stack --system-ghc --no-install-ghc --lock-file error-on-write)
mkdir consumer cabal stack
cp "$root/checks/archive-inventory/"{Main.hs,inventory-replay.cabal} consumer/
(cd "$root/archive-inventory" && cabal sdist --builddir="$work/build" --output-directory="$work")
tar -xzf archive-inventory-0.1.0.0.tar.gz
sed 's/^packages: .*/packages: [archive-inventory-0.1.0.0, consumer]/' "$root/stack.yaml" > stack.yaml
cp "$root/stack.yaml.lock" .
"${stack[@]}" build inventory-replay
tool=$("${stack[@]}" path --local-install-root)/bin/inventory-replay

# Only public fixture inputs, exported at exact revisions into scratch space.
fixture() {
  local name=$1 sha=$2
  git init --bare -q "$name.git"
  git -C "$name.git" fetch --quiet --depth=1 "https://github.com/black-belt-badger/$name.git" "$sha"
  test "$(git -C "$name.git" rev-parse FETCH_HEAD)" = "$sha"
  mkdir "$name"
  git -C "$name.git" archive "$sha" | tar -xf - -C "$name"
}
fixture ollama-api 078bd703d7edaa201a6cbd193e6a24f16ae9fca9
fixture hekate b45c749f5b9c18e4f03d74bfe86180056cdfd41f

# Keep Hpack rewrites away from the expected inputs.
cp -R ollama-api stack-source
(cd ollama-api && cabal sdist -v0 --list-only > "$work/ollama.list" &&
  cabal sdist --output-directory="$work/cabal")
(cd stack-source && "${stack[@]}" sdist --tar-dir "$work/stack")
(cd hekate && cabal sdist hekate-{shared,client,server} triage --output-directory="$work/cabal")
sha256sum cabal/*.tar.gz stack/*.tar.gz > archives.sha256

for locale in C C.UTF-8; do
  LC_ALL="$locale" "$tool" > "$locale.report"
done
cmp C.report C.UTF-8.report
cat C.report
echo "PASS identical reports under C and C.UTF-8"
