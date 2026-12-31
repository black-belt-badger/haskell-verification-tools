#!/usr/bin/env bash
# Networked preparation only. The resulting executables use local data.
set -euo pipefail
IFS=$'\n\t'
unset STACK_YAML GHC_ENVIRONMENT GHC_PACKAGE_PATH
cd -P -- "$(dirname "$0")/../.."
work=$(realpath -e -- "${1:?pass an empty absolute build directory}")
fetch_reader() {
  local repo=$1 revision=$2 path=$3
  local dst="$work/$repo"
  git init -q --bare "$dst"
  git -C "$dst" fetch -q --depth=1 "https://github.com/black-belt-badger/$repo.git" "$revision"
  git -C "$dst" show "$revision:$path/SourceArchive.hs" > "$work/$repo.hs"
}
fetch_reader sec-edgar-api 806f6e8bdc4492015702ede7a997321d33c5e11d ci
fetch_reader sec-edgar-client c66e53e226e8e8f0eec70466f491208ae90690a0 ci
fetch_reader ollama-api 4ec372b216814fc8031da664f42c991627bbb2e2 tools/verification
fetch_reader ollama-client 70c5df988f7b086580b3d67962ba77383c051d24 tools/verification

stack=(stack --system-ghc --no-install-ghc --lock-file error-on-write)
"${stack[@]}" build source-archive archive-read-check
for family in sec-edgar ollama; do
  cmp "$work/$family-api.hs" "$work/$family-client.hs"
  src="$work/$family-src"
  mkdir "$src"
  cp "$work/$family-api.hs" "$src/SourceArchive.hs"
  "${stack[@]}" exec -- \
    ghc --make -threaded -Wall -Wcompat -Werror -package zlib -package temporary \
    -i"$src" -outputdir "$src" checks/families/Main.hs -o "$work/$family"
done
