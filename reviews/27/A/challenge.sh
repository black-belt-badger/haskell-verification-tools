#!/bin/bash
set -euo pipefail

export TMPDIR="$PWD"
timeout 35s ghc -v0 -threaded -outputdir challenge-obj -i"$repo/quint-tlc/src" Challenge.hs -o challenge-probe
work=$(mktemp -d "$PWD/challenge.XXXXXXXX")
cd "$work"
mkdir bin cache temp
export TMPDIR="$work/temp" QUINT_TOOLS_DIR="$work/cache"
printf '#!/bin/sh\necho openjdk 21.0\n' >bin/java
cat >bin/sha256sum <<'SH'
#!/bin/sh
case "$3" in
  */quint-linux-amd64) echo f0fd6a0ce630fe581efb36af075d61a33a1d7070645deaca733d94b7860a6ec5;;
  */apalache.tgz) echo 8ac8488422c30d552735bae11b92a2d014d8e02e8608702acc08f9a2d8a9abb2;;
  *) exit 88;;
esac
SH
cat >cache/quint-linux-amd64 <<'SH'
#!/bin/sh
if [ "$1" = compile ]; then
  if [ "$FIXTURE" != no-tla ]; then echo fixture > "${4#--out=}"; fi
  exit 0
fi
bad='"errors":[{"explanation":"failure"}]'
good='"errors":[]'
case "$FIXTURE" in
  valid) fields=$good;;
  errors-first) fields="$bad,$good";;
  empty-first*) fields="$good,$bad";;
  *) exit 81;;
esac
printf '{"stage":"typechecking",%s,"modules":[{"name":"Example","declarations":[]}],"table":{},"types":{},"effects":{}}\n' "$fields" > "$3"
if [ "$FIXTURE" = empty-first-nonzero ]; then exit 23; fi
exit 0
SH
mkdir -p apalache/lib
echo fixture > apalache/lib/apalache.jar
tar -czf writable.tgz apalache
chmod 0500 apalache/lib
tar -czf readonly.tgz apalache
touch Example.qnt
chmod +x bin/* cache/quint-linux-amd64
timeout -k 1s 7s env PATH="$work/bin:/usr/bin:/bin" ../challenge-probe
