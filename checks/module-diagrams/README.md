# Offline Hekate module fixture

The five Hekate modules under [fixture/Hekate](fixture/Hekate) come from
[Hekate `f5d9157`](https://github.com/black-belt-badger/hekate/tree/f5d91574049de275b1016fc0dad6134c081a8ef3/packages/hekate-shared/src/Hekate).
Their [license](fixture/LICENSE) is included. The fixture uses the
`hekate-shared` unit ID from the [frozen Cabal plan](../plan-diagrams/default.json).
It adds a small generated probe to exercise an unused qualified import,
CPP and a module rename. The probe's switch is local to this fixture.

The replay invokes GHC 9.10.3 with the capture plugin. It checks the
imports of the real `Hekate.Shared`, a resolved Aeson unit, a source
position, the CPP switch and byte-identical copies across paths. It
rejects stale configuration, missing captures and unit mismatch. It also
checks that the JSON edges agree with the PlantUML arrows.

```sh
timeout -k 5s 240s ./checks/module-diagrams/replay.sh
```

Append `--pin` from a clean checkout of a published revision for an
independent Stack project locked to that SHA. The fixtures need only
local files and the prepared GHC and Stack dependencies. CI retains
three views for comparison.
