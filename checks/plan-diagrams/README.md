# Offline Hekate build-plan fixture

The checked-in plans are reduced projections of the frozen Hekate build
plans produced by [release verification at `f5d9157`](https://github.com/black-belt-badger/hekate/tree/f5d91574049de275b1016fc0dad6134c081a8ef3).
The same verification run produced the joint plan used in the
[Cabal origin handoff](https://github.com/black-belt-badger/haskell-verification-tools/issues/44#issuecomment-8237528908).
The original default and verification plans had SHA-256 values
`54695a2ed54b19d90806f9e5a9c32c9d66070c4a2bc713c33848b3ecfbc1ec82`
and `b81fc84d68e4203795eab9b28603c2cdb17de93bbb34ff4621909f710009fdde`.
They were produced with Cabal 3.16.1.0 and GHC 9.10.3.

Keep the rows for client, server, shared, Hekate tests, Triage, base,
hspec-discover and Warp when present. Filter both dependency arrays to
those unit IDs. Project checkout paths to relative package names and
remove binary and build directory paths. Preserve identities, resolved
flags, source digests and the direct edges between retained rows.
The projected fixture does not enumerate every real dependency.

The replay checks the direct root edges, Hekate's test-only Warp edge,
the hspec-discover executable and indirectly reached library,
and deterministic JSON and PlantUML. It also checks refusal of missing
roots, broken edges and an existing output directory. A variant with
more than one candidate dependency component checks the explicit
omission diagnostic.

Run from the tools root with Stack, GHC, jq and GNU coreutils available.

```sh
timeout -k 5s 240s ./checks/plan-diagrams/replay.sh
```

Append `--pin` to build a clean Stack consumer of the published checkout.
The executable uses only the local plans once built. Each invocation has
a five-second timeout. CI retains the six selected views as an artifact.
