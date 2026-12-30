#!/usr/bin/env bash
# Resolve the public commit from an isolated consumer, never a sibling checkout.
set -euo pipefail
unset STACK_YAML GHC_ENVIRONMENT GHC_PACKAGE_PATH
root=$(cd -P -- "$(dirname "$0")/../.." && pwd)
revision=$(git -C "$root" rev-parse --verify HEAD)
work=$(mktemp -d -t quint-consumer.XXXXXXXX)
work=$(cd -P -- "$work" && pwd)
trap 'rm -rf -- "$work"' EXIT
cd "$work"
mkdir consumer
cp "$root/checks/quint-consumer/"{Beacon.qnt,Main.hs,quint-consumer.cabal} consumer/
cd consumer
sed 's/^packages: .*/packages: [.]/' "$root/stack.yaml" > stack.yaml
cat >> stack.yaml <<YAML
extra-deps:
- git: https://github.com/black-belt-badger/haskell-verification-tools.git
  commit: '$revision'
  subdirs: [quint-tlc]
YAML
# The consumer's own revision cannot be embedded in its committed lock.
# Retain the locked snapshot and resolve only the public Git dependency.
cp "$root/stack.yaml.lock" .
stack=(stack --system-ghc --no-install-ghc)
echo "Resolving quint-tlc at $revision"
"${stack[@]}" ls dependencies > dependencies
diff -u <(sed -n '/^snapshots:/,$p' "$root/stack.yaml.lock") <(sed -n '/^snapshots:/,$p' stack.yaml.lock)
grep -Fx "    commit: $revision" stack.yaml.lock > /dev/null
grep -Fx '    subdir: quint-tlc' stack.yaml.lock > /dev/null
stack+=(--lock-file error-on-write)
"${stack[@]}" build quint-consumer
tool=$("${stack[@]}" path --local-install-root)/bin/quint-consumer
echo "Setup ${SECONDS}s, $(wc -l < dependencies) Stack entries"
java --version

# Only this temporary cache is ever changed, including the damage control.
export QUINT_TOOLS_DIR="$work/cache\quint" TMPDIR="$work/tmp"
mkdir "$QUINT_TOOLS_DIR" "$TMPDIR" "$work/no-download"
clean() {
  local leftovers assets
  leftovers=$(ls -A "$TMPDIR")
  assets=$(LC_ALL=C ls -A1 "$QUINT_TOOLS_DIR")
  if [[ -n "$leftovers" || $assets != $'apalache.tgz\nquint-linux-amd64' ]]; then
    echo "Unexpected files after verification" >&2
    ls -la "$TMPDIR" "$QUINT_TOOLS_DIR" >&2
    exit 1
  fi
}
echo "Cold pair, empty cache"
"$tool"
clean
# Refuse a fresh download even if the runner would otherwise recover.
printf '%s\n' '#!/bin/sh' 'echo "Unexpected warm download" >&2' 'exit 1' > "$work/no-download/curl"
chmod +x "$work/no-download/curl"
export PATH="$work/no-download:$PATH"
echo "Warm pair, downloads disabled"
"$tool"
clean

printf 'damaged\n' > "$QUINT_TOOLS_DIR/quint-linux-amd64"
status=0
"$tool" > "$work/out" 2> "$work/err" || status=$?
if [[ $status != 1 || -s "$work/out" ]] || ! grep -Fq 'Incorrect SHA-256 for quint-linux-amd64' "$work/err"; then
  echo "Expected a cached Quint digest failure, got exit $status" >&2
  cat "$work/out" "$work/err" >&2
  exit 1
fi
clean
echo "PASS damaged cached Quint rejected, workspaces and staging directories cleaned"
