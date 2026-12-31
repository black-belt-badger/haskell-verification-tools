# Offline Stack and Cabal build integration replay

The replay wraps native Stack and Cabal builds of a base-only probe in
two clean project directories. After each native build, the fixture
producer generates compiler-resolved imports from the bounded Hekate
module fixture and stages the frozen Hekate plan and both protocol
transcripts. The Cabal build also contributes its freshly resolved
probe plan. The Hekate structural bundle describes the frozen Cabal
configuration in both runs.

The checks compare clean and incremental outputs byte for byte, and
compare shared Hekate views across the two entry points. They also
exercise a library-only recipe, an empty recipe, skipped test evidence,
native build failure and a missing required capture. The probe builds
with `base` and has no dependency on the diagram tools.

Use the [pinned renderer assets](../../plan-diagrams/README.md#render-a-view-to-svg-offline)
and Java 21. The replay uses GHC 9.10.3, Stack 3.11.1 and Cabal 3.16.1.0.
Dependency setup for the tools comes before the bounded replay.

```sh
timeout -k 5s 240s ./checks/build-diagrams/replay.sh --local "$assets" "$output"
```

Append an optional fresh output path to keep both bundles. From a
clean checkout at a published commit, use `--pin` instead of `--local`
to build and lock all four tools packages in an independent Stack
project at that full Git SHA.
