#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'
checker=$(realpath -e -- "$1")
fixtures=$(cd -P -- "$(dirname "$0")" && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"

sec="$fixtures/sec-policy.json"
sec_replies="$fixtures/sec-responses.json"
ollama="$fixtures/ollama-policy.json"
ollama_replies="$fixtures/ollama-responses.json"
entry='https://hackage.haskell.org/package/ollama-client-0.1.1.0'
guide='https://github.com/black-belt-badger/ollama-client/blob/29bafd160ebee02b8ef1e19b397b83e898f95d49/docs/user/public-client-guide.md'
old="${guide/29bafd160ebee02b8ef1e19b397b83e898f95d49/0000000000000000000000000000000000000000}"

check() {
  timeout -k 1s 5s "$checker" check-published "$1" --offline "$2"
}
refuse() {
  local policy=$1 replies=$2
  shift 2
  local status=0
  check "$policy" "$replies" > out 2> err || status=$?
  if [[ $status != 1 || -s out ]]; then
    cat out err >&2
    exit 1
  fi
  for expected in "$@"; do grep -Fq -- "$expected" err || { cat err >&2; exit 1; }; done
}

refuse "$sec" "$sec_replies" \
  'manual/read-filing.md#read-a-complete-submission: Missing page HTTP 404' \
  'manual/read-filing.md#legacy-links-displaying-0001txt: Missing page HTTP 404' \
  'manual/downstream.md: Missing page HTTP 404'
echo "PASS all three SEC/EDGAR 404 links"
jq --arg root 'https://hackage.haskell.org/package/sec-edgar-client-0.1.3.0' '
  .[$root + "/manual/read-filing.md"] = {status:200,contentType:"text/html",
    body:"<h2 id=\"read-a-complete-submission\"></h2><h2 id=\"legacy-links-displaying-0001txt\"></h2>"} |
  .[$root + "/manual/downstream.md"] = {status:200,contentType:"text/html",body:"<h2>Downstream</h2>"}' \
  "$sec_replies" > corrected.json
check "$sec" corrected.json
check "$ollama" "$ollama_replies"

jq --arg guide "$guide" '.[$guide].contentType = "text/plain; charset=utf-8"' "$ollama_replies" > plain.json
refuse "$ollama" plain.json 'Expected rendered HTML' 'text/plain'
echo "PASS plain text cannot satisfy an anchor"
jq --arg guide "$guide" '.[$guide].body = "<h2>Run chat offline</h2>"' "$ollama_replies" > missing.json
refuse "$ollama" missing.json 'Missing rendered anchor "user-content-run-chat-offline"'
echo "PASS matching heading without its rendered anchor is refused"

jq --arg entry "$entry" --arg guide "$guide" '
  .[$entry].body |= sub("https://github.com[^#]+(?=#)"; "navigation-control") |
  .[$entry + "/navigation-control"] = {status:302,location:$guide}' "$ollama_replies" > hops.json
jq --arg entry "$entry" '.allowed += [$entry + "/navigation-control"] | .links[0].href = "navigation-control#run-chat-offline"' \
  "$ollama" > hops-policy.json
check hops-policy.json hops.json
jq --arg entry "$entry" --arg guide "$guide" --arg old "$old" '
  .[$old] = .[$guide] | .[$entry + "/navigation-control"].location = $old' hops.json > stale.json
jq --arg old "$old" '.allowed += [$old]' hops-policy.json > stale-policy.json
refuse stale-policy.json stale.json 'Unexpected final URL or revision' "$old"
refuse hops-policy.json stale.json 'Request URL is outside the allowlist' "$old"
echo "PASS stale 200 and disallowed redirect have distinct errors"
jq --arg entry "$entry" '.[$entry + "/navigation-control"].location = "navigation-control"' hops.json > loop.json
refuse hops-policy.json loop.json 'Redirect loop'
echo "PASS redirect loop is bounded"
jq --arg guide "$guide" '.[$guide].body = ("x" * 2097153)' "$ollama_replies" > oversized.json
refuse "$ollama" oversized.json 'Response exceeds 2 MiB'
echo "PASS response bound"
