# Cabal build-plan diagrams

The `plan-diagrams` executable turns one selected component of a resolved
Cabal plan into `evidence.json` and `dependencies.puml`. It includes
reachable build units, their recorded flags and source kinds, and the
direct edges recorded in `depends` and `exe-depends`. The JSON separately
lists nodes reached only indirectly from the selected root. If a
dependency unit has several possible components for an edge, the graph
shows the unit and the evidence records the ambiguity. Traversal stops
at that unit.

Run after the build has produced its plan, using the exact project root
and the revision represented by the checked-out sources. The configuration
label can use ASCII letters, digits, periods, underscores, hyphens and
plus signs. Use a new directory in a private staging tree.

```sh
stack run plan-diagrams -- dist-newstyle/cache/plan.json . hekate-client lib default "$revision" "$stage/client"
```

A Cabal tools project can call the same executable with
`cabal run plan-diagrams --` and those arguments. Use this invocation in
the caller's build after the applicable plan is ready. Declare separate
roots for libraries, executables and tests. The tool reads Cabal 3.16
plans and does not invoke Cabal or discover component edges from source.
The project owns the revision and configuration labels. The evidence
omits local paths and remote locations and retains available source
digests and Git revisions. The output is deterministic across checkout
paths and plan row order. Compare a freshly generated tree with tracked
output to detect edits or obsolete files.

This delivery emits PlantUML source. A renderer, SVG publication,
module-level imports, sequence diagrams and cross-repository composition
are separate work under [#15](https://github.com/black-belt-badger/haskell-verification-tools/issues/15).
The tool needs no renderer, Java or network to run.

From a checkout with the Stack dependencies available, run the
[offline Hekate fixture](../checks/plan-diagrams/README.md).

```sh
./checks/plan-diagrams/replay.sh
```

Append `--pin` from a clean checkout of a published revision to build in
an independent Stack project locked to that full Git SHA. The Git entry
includes `archive-inventory`, `cabal-origin` and `plan-diagrams`. The
tested plan is Linux, Stack 3.11.1 and GHC 9.10.3.
