# Offline pinned C4 project scenarios

This fixture reuses the [Hekate structural composition](../diagram-composition/README.md)
and [frozen protocol captures](../c4-views/README.md). It assigns them
to synthetic CLI and TUI runs in separate fixture repositories. Each
fixture transcript records the evidence digest of its executable plan.
The demo commits, publication commits, upgrade, and project identities
are test values.

Both scenarios initially resolve the same Hekate library pins. The
advanced TUI plan resolves a different revision. The replay verifies
missing exact library evidence before the corresponding catalog pins
advance, and checks that the original CLI entry and files stay byte
identical. It also checks skipped and removed views, tree drift, stable
output under reordered inputs, and refusal of altered manifests,
evidence, source, or build/run identities.

With the [renderer assets](../../plan-diagrams/README.md#render-a-view-to-svg-offline)
and Java 21 available, run the replay. Use `--pin` instead of
`--local` from a clean checkout at a published commit for an independent
Stack project locked to that full SHA.

```sh
./checks/c4-project/replay.sh --local "$assets" "$output"
```
