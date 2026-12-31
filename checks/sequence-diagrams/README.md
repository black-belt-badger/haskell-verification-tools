# Offline Hekate sequence replay

The two display fixtures are redacted excerpts from an installed Hekate
buyer and seller conversation capture. The capture came from
`./tools/verify-release package` at
`f5d91574049de275b1016fc0dad6134c081a8ef3`, using
`packaging/consumer/conversations.py`. The STDIO relay recorded the
request and any response for each completed frame. The excerpts preserve
frame order, method names and correlation IDs. They omit payloads and
show logical buyer and seller endpoints. The transcript fingerprint
refers to the complete capture.

- `display-nov.json` covers protocol `2025-11-25` and includes the
  one-way `notifications/initialized` frame.
- `display-jul.json` covers protocol `2026-07-28` and starts with
  `server/discover`.
- `interleaved.json` is a synthetic control. Two tracks reuse a request
  ID and observe process starts, exchanges and exits independently.

With the [renderer assets](../../plan-diagrams/README.md#render-a-view-to-svg-offline)
prepared and Java 21 on PATH, run the bounded replay.

```sh
./checks/sequence-diagrams/replay.sh --local "$assets" "$output"
```

The optional output path must be fresh. It retains the evidence,
PlantUML source and SVG for the recorded and synthetic views, plus
omission evidence for a skipped run. The replay verifies both recorded
frame sequences, rejects invalid evidence and checks deterministic SVG
bytes. Replay from a clean checkout with `--pin` to build the tool in
an independent Stack project locked to that full published Git SHA.
