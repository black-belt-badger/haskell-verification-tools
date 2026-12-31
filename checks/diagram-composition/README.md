# Offline pinned diagram composition

The fixture generates member publications from the reduced Hekate
Cabal plan at `f5d91574049de275b1016fc0dad6134c081a8ef3`. It selects the
client and shared libraries. The CLI and TUI are synthetic executables
in separate fixture repositories. Their reduced plans record a Git
dependency on the same Hekate client at the same build configuration,
using different resolved unit IDs from the Hekate checkout. The demo
commits, publication commits and Git archive hashes in the fixture are
test values. The dependency topology of the demos is synthetic.

The checked-in catalog pins the generated member manifests. The replay
compares reordered inputs from two paths, checks distinct roots and
shared libraries, removes the TUI view, and advances its pin to a plan
that uses a different Hekate revision. It refuses unpinned manifests and
edited evidence and exercises write and drift check in a disposable
project owner directory.

With the [renderer assets](../../plan-diagrams/README.md#render-a-view-to-svg-offline)
prepared and Java 21 on PATH, run the replay. Use `--pin` instead of
`--local` from a clean checkout at a published commit to run from a
fresh external Stack project pinned to that full Git SHA.

```sh
./checks/diagram-composition/replay.sh --local "$assets" "$output"
```
