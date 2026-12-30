#!/usr/bin/env bash
# Build the independent caller from the library sdist and two pinned programs.
set -euo pipefail
unset STACK_YAML GHC_ENVIRONMENT GHC_PACKAGE_PATH
root=$(cd -P "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d -t interactive-process.XXXXXXXX)
work=$(cd -P -- "$work" && pwd)
trap 'rm -rf -- "$work"' EXIT
cd "$work"
mkdir consumer
cp "$root/checks/interactive-process/"{Main.hs,interactive-replay.cabal} consumer/
(cd "$root/interactive-process" && cabal sdist --ignore-project --builddir="$work/sdist" --output-directory="$work")
tar -xzf interactive-process-0.1.0.0.tar.gz
sed 's/^packages: .*/packages: [interactive-process-0.1.0.0, consumer]/' "$root/stack.yaml" > stack.yaml
cp "$root/stack.yaml.lock" .
stack=(stack --system-ghc --no-install-ghc --lock-file error-on-write)
"${stack[@]}" build interactive-replay
tool=$("${stack[@]}" path --local-install-root)/bin/interactive-replay

fixture() {
  local repo=$1 commit=$2
  git init -q --bare "$repo.git"
  git -C "$repo.git" fetch -q --depth=1 "https://github.com/black-belt-badger/$repo.git" "$commit"
  test "$(git -C "$repo.git" rev-parse FETCH_HEAD)" = "$commit"
  mkdir "$repo"
  git -C "$repo.git" archive "$commit" | tar -xf - -C "$repo"
}
fixture hekate b45c749f5b9c18e4f03d74bfe86180056cdfd41f
fixture sec-edgar-demo e16362cafa19152b49a1c23ca4ab2306513f94f1
(
  cd hekate
  "${stack[@]}" build hekate-server
  "${stack[@]}" exec -- ghc -XGHC2021 -threaded -rtsopts -package hekate-shared -package hekate-server \
    -outputdir "$work/ghc" -o "$work/CancelHost" packaging/consumer/CancelHost.hs
)
(
  cd sec-edgar-demo
  "${stack[@]}" build sec-edgar-demo:exe:sec-edgar-demo
  "${stack[@]}" path --local-install-root > "$work/demo-root"
)
demo="$(cat demo-root)/bin/sec-edgar-demo"
"$tool" "$work/CancelHost" "$demo"

# A valid response with a diagnostic on the same line used to pass.
cat > noisy-host <<'EOF'
#!/usr/bin/env bash
set -eo pipefail
./CancelHost "$@" | sed -u '1s/^/NOISE /'
EOF
chmod +x noisy-host
if "$tool" "$work/noisy-host" "$demo" > noisy.log 2>&1; then
  echo "Accepted contaminated Hekate stdout" >&2
  exit 1
fi
grep -F 'invalid Hekate reply' noisy.log || { cat noisy.log >&2; exit 1; }
echo "Rejected contaminated Hekate stdout"
