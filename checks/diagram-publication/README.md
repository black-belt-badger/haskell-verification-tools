# Offline versioned Hekate diagrams

This fixture versions a dependency view from the frozen Hekate Cabal
plan and sequence views from the two recorded Hekate STDIO fixtures.
The recipe pins their source checkout. The replay compares the checked-in
tree against clean regeneration, exercises drift and stale-file removal,
and verifies that committing local generated output causes no drift.

With the [renderer assets](../../plan-diagrams/README.md#render-a-view-to-svg-offline)
prepared and Java 21 on PATH, run the replay. Use `--pin` instead of
`--local` from a clean checkout at a published commit to run from a
fresh external Stack project pinned to that full Git SHA.

```sh
./checks/diagram-publication/replay.sh --local "$assets" "$output"
```

Regenerate the checked-in fixture from the tools root with the following
command. The optional replay output path retains the complete and
reduced bundles and drift diagnostics.

```sh
fixture=checks/diagram-publication
revision=$(jq -er .sourceRevision "$fixture/recipe.json")
producer=$(realpath "$fixture/collect.sh")
stack run plan-diagrams -- build --write "$fixture/fixture" \
  "$fixture/recipe.json" "$revision" "$assets" -- "$producer" passed
```
