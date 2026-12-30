set -euo pipefail
d="$1/installation"
mkdir "$d"
cp -R checks/cabal-origin/probe "$d/"
sed '/^cp -R .*probe/d; /^export_source ollama-demo/,$d' checks/cabal-origin/fixtures.sh > "$d/fixtures.sh"
sed '/^main :: IO ()/,$d' checks/cabal-origin/Main.hs > "$d/Installed.hs"
printf '\nmain :: IO ()\nmain = installed\n' >> "$d/Installed.hs"
timeout -k 3s 100s stack --system-ghc --no-install-ghc --lock-file error-on-write exec -- ghc -v0 -threaded -package cabal-origin -package temporary -outputdir "$d" -o "$d/verify" "$d/Installed.hs"
cd "$d"
timeout -k 3s 100s bash fixtures.sh
timeout -k 2s 10s ./verify
sha256sum evidence/*.json evidence/*.txt
check() {
  local name=$1 reason=$2 status=0
  timeout -k 2s 10s ./verify >out 2>err || status=$?
  printf '%s exit=%s ' "$name" "$status"
  head -1 out
  head -1 err
  if [[ $reason == success ]]; then
    test "$status" = 0 && grep -q 'PASS fresh Cabal install' out || exit 1
  else
    test "$status" = 1 && test ! -s out && grep -Fq "$reason" err || exit 1
  fi
}
p=evidence/installed.json
mv "$p" original.json
check plan-missing 'does not exist'
head -c 20 original.json > "$p"
check plan-short 'installed.json'
jq '."install-plan" += [."install-plan"[] | select(."pkg-name"=="origin-probe" and ."component-name"=="lib") | .id="alternate"]' original.json > "$p"
check plan-ambiguous 'ambiguous origin-probe lib'
jq '(."install-plan"[] | select(."pkg-name"=="origin-probe" and ."component-name"=="lib") | ."pkg-src-sha256") = ("0"*64)' original.json > "$p"
check plan-conflict 'conflicting origins'
cp original.json "$p"
check plan-restored success
r=$(grep -l '^component: ComponentLib$' store/*/*/cabal-hash.txt)
test -f "$r"
mv "$r" valid
check receipt-missing 'does not exist'
head -c 20 valid > "$r"
check receipt-short 'receipt package mismatch'
cat valid valid > "$r"
check receipt-duplicate 'missing or repeated receipt field pkgid'
sed 's/^deps:.*/deps: other-unit/' valid > "$r"
check receipt-conflict 'receipt dependencies mismatch'
cp valid "$r"
chmod 000 "$r"
check receipt-denied 'permission denied'
chmod 600 "$r"
check receipt-restored success
