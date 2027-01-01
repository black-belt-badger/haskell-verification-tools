#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'
tool=$(realpath -e -- "$1")
assets=$2
output=$3
here=$(cd -P -- "$(dirname "$0")" && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"

"$here/../diagram-composition/prepare.sh" "$tool" "$assets" "$PWD/members"
mkdir cli tui owner
makeCapture() {
  local host=$1 revision build
  revision=$(jq -er .sourceRevision "members/$host/index.json")
  build=$(jq -er '.views[0].evidenceSha256' "members/$host/index.json")
  jq -n --arg rev "$revision" --arg run "$host-run" --arg build "$build" '
    def exchange($id;$method):
      [{ref:($id+"/request"),kind:"request",from:"buyer",to:"seller",correlation:$id,method:$method},
       {ref:($id+"/reply"),kind:"reply",from:"seller",to:"buyer",correlation:$id}];
    {schema:1,revision:$rev,run:$run,scenario:$run,binding:"stdio",protocol:"fixture",
     outcome:"passed",producer:"fixtures/portable",sourceSha256:("a"*64),buildEvidenceSha256:$build,
     participants:["buyer","seller"],tracks:[
       {id:"relay",events:exchange("portable";"portable/check")},
       {id:"other",events:(exchange("roundtrip";"integer/roundtrip")+
         [{ref:"buyer/exit",kind:"exit",from:"buyer"},{ref:"seller/exit",kind:"exit",from:"seller"}])}]}' > "$host.json"
  jq -n --arg rev "$revision" --arg run "$host-run" '{schema:1,sourceRevision:$rev,
    views:[{name:"runtime",kind:"c4-dynamic",transcript:"run.json",track:"relay",run:$run}]}' > "$host-recipe.json"
}
makeCapture cli
makeCapture tui
cp cli.json unmapped.json
jq --slurpfile refs "$here/references.json" '.requirementReferences=$refs[0]' unmapped.json > cli.json

build() {
  local host=$1 mode=$2 revision
  revision=$(jq -er .revision "$host.json")
  "$tool" build "$mode" "$host" "$host-recipe.json" "$revision" "$assets" -- \
    bash -c 'cp "$1" "$PLAN_DIAGRAMS_CAPTURE_DIR/run.json"' capture "$PWD/$host.json"
}
build cli --write
build tui --write
cli=cli/derived/repo/diagrams/runtime
tui=tui/derived/repo/diagrams/runtime
jq -e --slurpfile refs "$here/references.json" '.requirementReferences==[$refs[0][0]] and
    .scope=="test-run" and .track=="relay" and
    [.relationships[].observedIn.event.ref]==["portable/request","portable/reply"]' "$cli/evidence.json" > /dev/null
jq -e 'has("requirementReferences")|not' "$tui/evidence.json" > /dev/null
cp cli.json mapped.json
jq '.requirementReferences |= reverse' mapped.json > cli.json
build cli --check
cp -R "$cli" original

catalog() {
  local output=$1 cli_pin tui_pin
  cli_pin=$(sha256sum members/cli-run/index.json | cut -d' ' -f1)
  tui_pin=$(sha256sum members/tui-run/index.json | cut -d' ' -f1)
  jq --arg cli "$cli_pin" --arg tui "$tui_pin" '
    .scenarios[0].runtime.manifestSha256=$cli | .scenarios[1].runtime.manifestSha256=$tui' \
    "$here/../c4-project/pins.json" > "$output"
}
cp -R cli/derived/repo/diagrams members/cli-run
cp -R tui/derived/repo/diagrams members/tui-run
catalog pinned.json
compose() {
  "$tool" compose-c4 "$1" owner "$2" members "$assets"
}
compose --write pinned.json
project=owner/derived/project/c4
jq -e --slurpfile refs "$here/references.json" '
  .scope=="separate-test-runs" and (.scenarios[0].requirementReferences==[$refs[0][0]]) and
  ((.scenarios[1] | has("requirementReferences"))|not)' "$project/evidence.json" > /dev/null
cmp "$cli/evidence.json" "$project/scenarios/cli/evidence.json"
cp -R "$project" mapped-project
echo "PASS explicit source pins survive repository and project views; the unmapped run and other track add no references"

"$tool" compose "$here/../diagram-composition/pins.json" members "$assets" dependencies
jq -n --arg rev "$(jq -er .revision cli.json)" '
  {schema:1,repository:"diagram-fixture/project",revision:$rev,repositoryVisibility:"public",sitePublic:true,
   publicMembers:{"black-belt-badger/hekate":true,"diagram-fixture/cli":true,"diagram-fixture/tui":true,
                  "diagram-fixture/requirements":true}}' > public.json
pages() {
  "$tool" pages dependencies "$1" "$assets" "$2" --c4 "$3"
}
pages public.json site "$project"
cmp "$project/evidence.json" site/c4/evidence.json
grep -Fq 'https://github.com/diagram-fixture/requirements/blob/eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee/packages/hekate-shared/src/Hekate/Contract.hs#L24' site/c4/index.html
if grep -Fq HK-PORT-02 site/c4/index.html; then exit 1; fi
jq 'del(.publicMembers["diagram-fixture/requirements"])' public.json > private-source.json
if pages private-source.json refused "$project" > pages.log 2>&1; then exit 1; fi
grep -Fxq 'A C4 requirement source is outside the Pages audience' pages.log
cp -R "$project" forged
jq 'del(.scenarios[0].requirementReferences)' "$project/evidence.json" > forged/evidence.json
if pages public.json refused forged > pages.log 2>&1; then exit 1; fi
grep -Fxq 'C4 Pages requirement references differ from the run evidence for cli' pages.log
test ! -e refused
echo "PASS Pages preserves the pinned references and refuses a private source or an altered index"

jq '.requirementReferences[0].event="unknown/event"' mapped.json > cli.json
if build cli --write > build.log 2>&1; then exit 1; fi
grep -Fq 'Missing, invalid or stale C4 transcript' build.log
jq '.requirementReferences[0].requirement.path="../not-a-source"' mapped.json > cli.json
if build cli --write > build.log 2>&1; then exit 1; fi
grep -Fq 'Missing, invalid or stale C4 transcript' build.log
diff -r original "$cli"

cp unmapped.json cli.json
if build cli --check > drift.log 2>&1; then exit 1; fi
grep -Fxq 'changed runtime/evidence.json' drift.log
build cli --write
jq -e 'has("requirementReferences")|not' "$cli/evidence.json" > /dev/null
cmp original/c4-dynamic.svg "$cli/c4-dynamic.svg"
cp -R cli/derived/repo/diagrams/. members/cli-run/
catalog advanced.json
if compose --check advanced.json > drift.log 2>&1; then exit 1; fi
grep -Fxq 'changed evidence.json' drift.log
compose --write advanced.json
jq -e 'all(.scenarios[]; has("requirementReferences")|not)' "$project/evidence.json" > /dev/null
diff -r mapped-project/scenarios/tui "$project/scenarios/tui"
echo "PASS invalid mappings fail and removing a mapping changes both evidence indexes without changing the SVG"

if [[ -n $output ]]; then
  mkdir "$output"
  cp -R mapped-project site "$output/"
  cp -R "$project" "$output/without-references"
fi
