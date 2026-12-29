#!/usr/bin/env bash
# Package the public API, then use it from an independent locked Stack project.
set -euo pipefail
umask 022
unset STACK_YAML GHC_ENVIRONMENT GHC_PACKAGE_PATH
root=$(cd -P "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d -t cabal-origin.XXXXXXXX)
work=$(cd -P -- "$work" && pwd)
echo "Retained Cabal plans and logs in $work/evidence"
cd "$work"
mkdir consumer
cp "$root/checks/cabal-origin/"{Main.hs,origin-replay.cabal} consumer/
for pkg in archive-inventory cabal-origin; do
  (cd "$root/$pkg" && cabal sdist --ignore-project --builddir="$work/sdist-$pkg" --output-directory="$work")
  tar -xzf "$pkg-0.1.0.0.tar.gz"
done
sed 's/^packages: .*/packages: [archive-inventory-0.1.0.0, cabal-origin-0.1.0.0, consumer]/' "$root/stack.yaml" > stack.yaml
cp "$root/stack.yaml.lock" .
stack=(stack --system-ghc --no-install-ghc --lock-file error-on-write)
"${stack[@]}" build origin-replay
tool=$("${stack[@]}" path --local-install-root)/bin/origin-replay
"$root/checks/cabal-origin/fixtures.sh"
"$tool" 2>&1 | tee evidence/replay.log
