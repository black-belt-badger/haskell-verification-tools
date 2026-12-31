#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'
tool=$1
assets=$2
output=$3
here=$(cd -P -- "$(dirname "$0")" && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir "$output"

hekate=f5d91574049de275b1016fc0dad6134c081a8ef3
new_hekate=dddddddddddddddddddddddddddddddddddddddd
cli=1111111111111111111111111111111111111111
tui=2222222222222222222222222222222222222222
new_tui=3333333333333333333333333333333333333333
plan="$here/../plan-diagrams/default.json"

publish() {
  local project=$1 revision=$2 input=$3
  "$tool" build --write "$project" "$PWD/$project.json" "$revision" "$assets" -- \
    bash -c 'cp "$1" "$PLAN_DIAGRAMS_CAPTURE_DIR/plan.json"' capture "$input"
  mv "$project/derived/repo/diagrams" "$output/$project"
}

mkdir hekate
jq -n --arg rev "$hekate" '{schema:1,sourceRevision:$rev,views:
  (["client","shared"] | map({name:.,kind:"dependencies",plan:"plan.json",
    package:("hekate-"+.),component:"lib",configuration:"hekate-cabal-default"}))}' > hekate.json
publish hekate "$hekate" "$plan"

demo() {
  local project=$1 executable=$2 revision=$3 library_revision=$4
  mkdir "$project"
  jq --arg demo "$executable" --arg revision "$library_revision" '
    ."install-plan" |=
      (map(select(."pkg-name" == "base" or ."pkg-name" == "hekate-client" or ."pkg-name" == "hekate-shared")) |
       map(if ."type" == "configured" then
         ."pkg-src" = {type:"source-repo","source-repo":
           {type:"git",location:"https://github.com/black-belt-badger/hekate.git",tag:$revision}} |
         ."pkg-src-sha256" = ("a" * 64) | del(."build-info") |
         .id |= sub("inplace$"; "store") | .depends |= map(sub("inplace$"; "store"))
       else . end) +
       [{type:"configured",id:($demo+"-inplace"),"pkg-name":$demo,"pkg-version":"0.1.0.0",
         style:"local",flags:{},"pkg-src":{type:"local",path:"."},"component-name":("exe:"+$demo),
         depends:["hekate-client-0.1.0.0-store"],"exe-depends":[]}])
  ' "$plan" > "$project-plan.json"
  jq -n --arg rev "$revision" --arg demo "$executable" '{schema:1,sourceRevision:$rev,views:
    [{name:$demo,kind:"dependencies",plan:"plan.json",package:$demo,component:("exe:"+$demo),
      configuration:"hekate-cabal-default"}]}' > "$project.json"
  publish "$project" "$revision" "$PWD/$project-plan.json"
}
demo cli hekate-cli "$cli" "$hekate"
demo tui hekate-tui "$tui" "$hekate"
demo tui-next hekate-tui "$new_tui" "$new_hekate"
