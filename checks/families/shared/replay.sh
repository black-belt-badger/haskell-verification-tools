#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'
unset STACK_YAML GHC_ENVIRONMENT GHC_PACKAGE_PATH
root=$(cd -P -- "$(dirname "$0")/../../.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
cp "$root/checks/families/Main.hs" "$root/checks/families/shared/"{SourceArchive.hs,source-archive-replay.cabal} .
cp "$root/stack.yaml.lock" .
sed 's/^packages: .*/packages: [.]/' "$root/stack.yaml" > stack.yaml
stack=(stack --system-ghc --no-install-ghc)
case "${1:---local}" in
  --local) printf 'extra-deps:\n- "%s/source-archive"\n' "$root" >> stack.yaml ;;
  --pin)
    revision=$(git -C "$root" rev-parse HEAD)
    cat >> stack.yaml <<EOF
extra-deps:
- git: https://github.com/black-belt-badger/haskell-verification-tools.git
  commit: '$revision'
  subdirs: [source-archive]
EOF
    "${stack[@]}" ls dependencies > dependencies
    grep -Fx "    commit: $revision" stack.yaml.lock
    grep -Fx '    subdir: source-archive' stack.yaml.lock
    diff -u <(sed -n '/^snapshots:/,$p' "$root/stack.yaml.lock") <(sed -n '/^snapshots:/,$p' stack.yaml.lock)
    ;;
  *) exit 2 ;;
esac
stack+=(--lock-file error-on-write)
"${stack[@]}" build
binary=$("${stack[@]}" path --local-install-root)/bin/source-archive-replay
for family in sec-edgar ollama; do
  ln -s "$binary" "$family"
  timeout -k 5s 90s "./$family"
done

# Optionally replay real Cabal archives with the bare clones from prepare.sh.
if [[ $# -eq 2 ]]; then
  fixtures=$(realpath -e -- "$2")
  for family in sec-edgar ollama; do
    for role in api client; do
      package="$family-$role"
      repo="$fixtures/$package"
      source="$scratch/$package-source"
      output="$scratch/$package-output"
      mkdir "$source" "$output"
      git -C "$repo" archive FETCH_HEAD | tar -xf - -C "$source"
      (cd "$source"
       cabal sdist --output-directory="$output"
       cabal sdist --list-only > "$output/manifest")
      archives=("$output"/*.tar.gz)
      test "${#archives[@]}" -eq 1
      archive="${archives[0]}"
      top=$(basename "$archive" .tar.gz)
      gzip -dc "$archive" | tar --delete -f - "$top/$package.cabal" | gzip > "$output/missing.gz"
      for reviewer in "$fixtures/$family" "$scratch/$family"; do
        stage=$(mktemp -d "$output/review.XXXXXXXX")/stage
        timeout -k 2s 30s "$reviewer" "$source" "$top" "$output/manifest" "$archive" "$stage" accept
        timeout -k 2s 30s "$reviewer" "$source" "$top" "$output/manifest" "$output/missing.gz" "$stage-missing" "$top/$package.cabal"
      done
    done
  done
fi
