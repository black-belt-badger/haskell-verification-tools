#!/bin/bash
set -eu

export TMPDIR="$PWD"
timeout 35s ghc -v0 -threaded -outputdir public-obj -i"$repo/quint-tlc/src" Public.hs -o public-probe
work=$(mktemp -d "$PWD/mock.XXXXXXXX")
cd "$work"
mkdir bin cache temp
export TMPDIR="$work/temp" QUINT_TOOLS_DIR="$work/cache"
cat >bin/java <<'SH'
#!/bin/sh
if [ "$1" = "--version" ]; then echo 'openjdk 21.0'; exit; fi
echo 'TLC ran'
case "$FIXTURE" in
  fifo) /usr/bin/mkfifo trace.json;;
  loop) /usr/bin/ln -s trace.json trace.json;;
  directory) /usr/bin/mkdir trace.json;;
esac
SH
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
if [ "$FIXTURE" = unreadable ]; then
  /usr/bin/mkdir -m 000 "$QUINT_HOME/no-access"
fi
if [ "$1" = typecheck ]; then
  echo '{"stage":"typechecking","errors":[],"modules":[{"name":"Example","declarations":[]}],"table":{},"types":{},"effects":{}}' > "$3"
fi
SH
printf '#!/bin/sh\nexit 0\n' >bin/tar
touch cache/apalache.tgz Example.qnt
chmod +x bin/* cache/quint-linux-amd64
timeout -k 1s 5s env PATH="$work/bin" ../public-probe
