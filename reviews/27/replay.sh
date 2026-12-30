#!/usr/bin/env bash
# Run as a non-root user from a Git clone containing the pinned revision.
set -euo pipefail
pin=dea68e3498f0f2405e4b8c3ea9df9f820fd17691
here=$(cd -P -- "$(dirname "$0")" && pwd)
test "$(id -u)" != 0
work=$(mktemp -d)
work=$(cd -P -- "$work" && pwd)
echo "Retained offline results in $work"
mkdir "$work/source"
git -C "$here/../.." archive "$pin" | tar -xf - -C "$work/source"
cp -R "$here"/{A,B,controls,installed.sh} "$work/"
cd "$work"
unset STACK_YAML GHC_ENVIRONMENT GHC_PACKAGE_PATH
export repo="$work/source" LC_ALL=C.UTF-8
# Only loopback is needed for ephemeral endpoint leases. Drop namespace
# capabilities before testing filesystem permission failures.
exec unshare --map-current-user --net --keep-caps bash -ec '
  ip link set lo up
  test "$(ip -o link | wc -l)" = 1
  exec setpriv --ambient-caps=-all --inh-caps=-all --bounding-set=-all \
    timeout -k 5s 600s bash "$1" "$PWD"
' review "$here/suite.sh"
