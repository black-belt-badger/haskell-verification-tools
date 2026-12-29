#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

cd "$root"
stack_args=(--system-ghc --no-install-ghc --lock-file error-on-write)
stack "${stack_args[@]}" build haddock-bundles
tool="$(stack "${stack_args[@]}" path --local-install-root)/bin/haddock-bundles"
policy="$root/checks/haddock/sec-edgar.json"

mkdir "$work/source-archives" "$work/project"
source_archive() {
  local repo=$1 commit=$2 checkout="$work/$1"
  # Fetch the public fixture sources by exact revision; packaging never uses the network.
  git init -q "$checkout"
  git -C "$checkout" fetch --quiet --depth=1 "https://github.com/black-belt-badger/$repo.git" "$commit"
  git -C "$checkout" checkout --quiet --detach FETCH_HEAD
  test "$(git -C "$checkout" rev-parse HEAD)" = "$commit"
  (cd "$checkout" && cabal sdist --output-directory="$work/source-archives")
}
source_archive sec-edgar-api 396cb13f53a8564004392e9df41dc1b8e5785a07
source_archive sec-edgar-client 8649735503e59d9aa92ce5229080821f459e0be6

cd "$work/project"
for archive in "$work"/source-archives/*.tar.gz; do tar -xzf "$archive"; done
printf 'packages: sec-edgar-api-0.1.0.0 sec-edgar-client-0.1.0.0\n' > cabal.project
# The first pass may fetch dependencies. The second uses the paired Haddock interfaces.
cabal haddock -j2 --haddock-for-hackage all
build="dist-newstyle/build/x86_64-linux/ghc-9.10.3"
api_docs="$build/sec-edgar-api-0.1.0.0/doc/html"
client_docs="$build/sec-edgar-client-0.1.0.0/l/client-internal/doc/html"
ln -sf sec-edgar-api-0.1.0.0-docs "$api_docs/sec-edgar-api"
ln -sf sec-edgar-client-0.1.0.0-docs/client-internal "$client_docs/sec-edgar-client"
cabal haddock --offline -j2 --haddock-for-hackage --haddock-option=--pretty-html all

private="$client_docs/sec-edgar-client-0.1.0.0-docs/client-internal/src/SEC.Edgar.Client.Internal.html"
for locale in C C.utf8; do
  out="$work/$locale"
  mkdir "$out"
  for package in sec-edgar-api sec-edgar-client; do
    name="$package-0.1.0.0"
    private_arg=()
    if [[ $package == sec-edgar-client ]]; then private_arg=(--private-source "$private"); fi
    LC_ALL="$locale" "$tool" --policy "$policy" pack "$work/source-archives/$name.tar.gz" \
      "dist-newstyle/$name-docs.tar.gz" "$out/$name-docs.tar.gz" "${private_arg[@]}"
  done
  LC_ALL="$locale" "$tool" --policy "$policy" check \
    "$out/sec-edgar-api-0.1.0.0-docs.tar.gz" "$out/sec-edgar-client-0.1.0.0-docs.tar.gz" --regression
done
for package in sec-edgar-api sec-edgar-client; do
  cmp "$work/C/$package-0.1.0.0-docs.tar.gz" "$work/C.utf8/$package-0.1.0.0-docs.tar.gz"
done
