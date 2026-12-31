# Offline observed Hekate C4 views

The fixture uses the [frozen Hekate Cabal plan](../plan-diagrams/README.md)
and [redacted installed protocol captures](../sequence-diagrams/README.md)
at `f5d91574049de275b1016fc0dad6134c081a8ef3`. The installed test
producer launches buyer and seller and prints each completed capture
only after it observes both subprocesses exit successfully. The replay
projects those two successful waits into independent exit records.
It preserves the ordered protocol frames in the relay track.
[Hekate producer](https://github.com/black-belt-badger/hekate/blob/f5d91574049de275b1016fc0dad6134c081a8ef3/packaging/consumer/conversations.py)

The replay checks a library-only omission, two C4-PlantUML views for
each protocol date, deterministic publication across clean paths,
and removal of unsupported or skipped relationships. It also checks
that malformed, missing or stale captures and extra includes fail.
The diagram scope is the installed test run.

With the [renderer assets](../../plan-diagrams/README.md#render-a-view-to-svg-offline)
and Java 21 available, run the replay. Use `--pin` instead of
`--local` from a clean checkout of a published revision for an
independent Stack project locked to that full SHA.

```sh
./checks/c4-views/replay.sh --local "$assets" "$output"
```
