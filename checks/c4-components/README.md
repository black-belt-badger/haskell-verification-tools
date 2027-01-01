# Bounded Hekate component wiring replay

The synthetic executable decodes a request, applies a buyer policy,
and produces a seller decision. A second assembly removes the policy
and connects the decoder directly to the decision. Both execute and
check their result before the build consumes the wiring capture.

The replay checks source sites and the executable boundary, compares
regenerated output, and covers absent wiring, stale or mismatched
captures, invalid connections, and the renderer's containment rules.

With the [pinned renderer assets](../diagram-svg/README.md) prepared,
run `checks/c4-components/replay.sh --local ASSET_DIR OUTPUT_DIR`. Use
`--pin` from the landed checkout to build the fixture and tooling in
a clean external Stack project. Both replays run the fixture offline.
