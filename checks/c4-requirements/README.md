# Bounded Hekate requirement references replay

The synthetic CLI run maps observations to two pinned declarations
using Hekate's Portable requirement IDs as examples. The selected
relay track carries one mapping. The independent TUI run has no
mapping, and the mapped CLI event on the other track stays outside
the selected view.

The replay checks repository and project indexes, rejects invalid
mappings, and checks Pages with an allowed source, a source outside
the audience, and an index missing a reference present in its run
evidence. Removing the CLI map changes the evidence while retaining
the original SVG and the independent TUI scenario.

Use `checks/c4-requirements/replay.sh --local ASSET_DIR OUTPUT_DIR`
with the [pinned renderer assets](../diagram-svg/README.md). Use
`--pin` for a clean external Stack consumer at the landed commit.
Both replays use versioned synthetic inputs offline.
