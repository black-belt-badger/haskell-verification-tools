#!/bin/bash
set -euo pipefail
export TMPDIR="$PWD/buildtmp"
mkdir -p "$TMPDIR" obj
timeout 35 ghc -v0 -threaded -package aeson -package temporary -package network -i"$repo/quint-tlc/src" -outputdir obj -o probe Probe.hs
dir=$(mktemp -d "$PWD/run.XXXXXX")
cd "$dir"
mkdir tmp cache bin
export TMPDIR="$PWD/tmp" QUINT_TOOLS_DIR="$PWD/cache"
touch cache/apalache.tgz Fixture.qnt
cat > cache/quint-linux-amd64 <<'INNER'
#!/bin/sh
if [ "$1" = compile ]; then exit 0; fi
echo diagnostic >&2
tail='"modules":[{"name":"Example","declarations":[]}],"table":{},"types":{},"effects":{}}'
case "$PROBE_MODE" in
 duplicate) printf '%s' '{"stage":"typechecking","errors":[],"errors":[{"explanation":"bad"}],'"${tail}" > "$3";;
 malformed-errors) printf '%s' '{"stage":"typechecking","errors":[{"explanation":"original"},{}],"message":"summary"}' > "$3"; exit 23;;
 *) printf '%s' '{"stage":"typechecking","errors":[],'"${tail}" > "$3";;
esac
case "$PROBE_MODE" in
  unreadable) chmod 000 "$3"; exit 23;;
  nonzero) exit 23;;
esac
exit 0
INNER
cat > bin/java <<'INNER'
#!/bin/sh
if [ "$1" = --version ]; then echo "openjdk 21"; exit 0; fi
echo "Error: diagnostic" >&2
case "$PROBE_MODE" in
  fifo) mkfifo trace.json;;
  deny) touch trace.json; chmod 000 trace.json;;
  *) mkdir trace.json;;
esac
exit 12
INNER
cat > bin/sha256sum <<'INNER'
#!/bin/sh
case "$3" in
 */apalache.tgz) echo 8ac8488422c30d552735bae11b92a2d014d8e02e8608702acc08f9a2d8a9abb2;;
 *) echo f0fd6a0ce630fe581efb36af075d61a33a1d7070645deaca733d94b7860a6ec5;;
esac
INNER
printf '#!/bin/sh\nexit 0\n' > bin/tar
printf '#!/bin/sh\nexit 99\n' > bin/curl
chmod +x bin/* cache/quint-linux-amd64
export PATH="$PWD/bin:/usr/bin:/bin"
timeout -k 2 15 ../probe
echo "residual workspaces $(ls -A tmp |wc -l)"
chmod -R u+rwX tmp
