#!/usr/bin/env bash
# Run in a new scratch directory. Keep Cabal's original plans and logs.
set -euo pipefail
here=$(cd -P "$(dirname "$0")" && pwd)
work=$(pwd -P)
mkdir evidence store
log() {
  local file="$work/evidence/$1.log"
  shift
  echo "Running $*"
  "$@" > "$file" 2>&1 || { tail -40 "$file" >&2; return 1; }
}
export_source() {
  local name=$1 sha=$2
  git init --bare -q "$name.git"
  git -C "$name.git" fetch --quiet --depth=1 "https://github.com/black-belt-badger/$name.git" "$sha"
  test "$(git -C "$name.git" rev-parse FETCH_HEAD)" = "$sha"
  mkdir "$name"
  git -C "$name.git" archive "$sha" | tar -xf - -C "$name"
}
cabal=(cabal --store-dir="$work/store")
index=--index-state=2026-12-23T20:56:35Z
install_plan() {
  local name=$1 dir=$2 exe=$3
  shift 3
  mkdir "$dir"
  (cd "$name" && log "$dir-sdist" cabal sdist --output-directory="$work/$dir")
  (cd "$dir"
   printf 'packages: %s\n' ./*.tar.gz > cabal.project
   log "$dir" "${cabal[@]}" install "exe:$exe" --builddir="$PWD/build" \
      --installdir="$PWD/bin" --install-method=copy --offline "$index" "$@"
   cp build/cache/plan.json "$work/evidence/$dir.json")
}
cp -R "$here/probe" probe
install_plan probe installed origin-probe
for receipt in store/*/*/cabal-hash.txt; do
  cp "$receipt" "evidence/$(basename "$(dirname "$receipt")").txt"
done
mkdir empty
(cd empty
 output=$("$work/installed/bin/origin-probe")
 test "$output" = 'fresh store')
export_source ollama-demo ca6f95efc8d20a44f800bfa1f03cccb8a7796c8a
export_source sec-edgar-client 061e63193e21484027085b337c7b46586a2c84af
export_source sec-edgar-demo e16362cafa19152b49a1c23ca4ab2306513f94f1
(cd ollama-demo
 log ollama "${cabal[@]}" build all --enable-tests --dry-run --offline "$index"
 cp dist-newstyle/cache/plan.json "$work/evidence/ollama.json")
(cd sec-edgar-client/examples/downstream
 log filing "${cabal[@]}" build all --dry-run --offline "$index"
 cp dist-newstyle/cache/plan.json "$work/evidence/filing.json"
 log git "${cabal[@]}" build --dry-run --project-file=cabal.project.git --builddir=git-build "$index"
 cp git-build/cache/plan.json "$work/evidence/git.json")
install_plan sec-edgar-demo demo sec-edgar-demo --dry-run
export_source ollama-api 6fc7bf34e9cbd6cfb976dc8347d0263f0c2aa8ab
mkdir replacement
(cd ollama-api && log candidate-sdist cabal sdist --output-directory="$work/replacement")
(cd replacement
 printf 'packages: ../ollama-demo/ ./ollama-api-0.1.3.0.tar.gz\n' > cabal.project
 log candidate "${cabal[@]}" build all --enable-tests --dry-run --offline "$index"
 cp dist-newstyle/cache/plan.json "$work/evidence/candidate.json")
tar -xOf replacement/ollama-api-0.1.3.0.tar.gz ollama-api-0.1.3.0/ollama-api.cabal > evidence/candidate.cabal
