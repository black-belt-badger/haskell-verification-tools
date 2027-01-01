# Shared Haskell tools for Black Belt Badger

Black Belt Badger (BBB) develops its shared Haskell tools here. They extend
Stack, Cabal and other Haskell tools with checks that projects can use
independently. Projects outside BBB can use them too.

Our **Software Factory** is how we build, test and release software and
keep the evidence behind each decision. For example, a build may succeed
even though Cabal picked up an installed copy of a library. The tools here
let a project check exactly which copy it tested, what it shipped and
whether the results support its requirements.

## Choose a tool

| What do you need to know? | Tool | What you get |
| --- | --- | --- |
| Did Cabal use my checkout? | [cabal-origin](cabal-origin/README.md) · library | Dependency paths, package origins and checks on installed files |
| Which libraries, tools and modules does this component use? | [plan-diagrams](plan-diagrams/README.md) · command | Cabal plan edges, GHC-resolved imports and PlantUML source |
| Did the release include the right files? | [archive-inventory](archive-inventory/README.md) · library | Missing, unexpected or changed files and executable permissions |
| Are generated files ready to commit? | [artifact-generation](artifact-generation/README.md) · command | Staged updates and read-only checks of declared outputs |
| Did Stack and npm select the same Git commit? | [shared-git-pin](shared-git-pin/README.md) · command | Read-only comparison of one Git dependency across both manifests and locks |
| Can I stage this source archive? | [source-archive](source-archive/README.md) · library | Bounded archive review and staging using SEC/EDGAR or Ollama policy |
| Did the archive reviewer stop reading at the limit? | [archive-read-check](archive-read-check/README.md) · command | Measured reads from files and pipes for the SEC/EDGAR reviewer |
| Will the documentation work outside the build directory? | [haddock-bundles](haddock-bundles/README.md) · command | Packaged API documentation and offline checks for links and anchors |
| Can a sequence of steps break a rule? | [quint-tlc](quint-tlc/README.md) · library | Typechecked Quint data or model-checking results with a trace when available |
| How can a test talk to a running program? | [interactive-process](interactive-process/README.md) · library | Separate input, output and error streams with a deadline and cleanup |
| Did a change introduce Python? | [python-guard](python-guard/README.md) · command | Differences from a reviewed baseline in staged files and release archives |
| Which rollout items are complete? | [rollout-summary](rollout-summary/README.md) · command | Markdown and JSON reports from public GitHub relationships and build results |

The archive read command is named `check-archive-reads`. The other commands
use their package names. Each guide includes a worked example and a failure
you can reproduce. The calling project chooses its requirements, models,
trusted inputs and acceptance criteria.

## Follow a release across repositories

The [SEC/EDGAR and Ollama examples](checks/families/README.md) follow
an API archive through Client installation to an original Demo and explain
where each Brick Demo fits. Both families share verification tools. Each
chooses its release pins, compiler plans, archive limits and expected behavior.

For example, an archive with 129 regular files passes SEC/EDGAR's count
check and fails Ollama's. The [offline comparison](checks/families/README.md#run-the-archive-comparison)
runs the same inputs through both families' actual source reviewers.

## Try a check locally

From a clean checkout on x86-64 Linux, use Stack 3.11.1 and GHC 9.10.3
(the Glasgow Haskell Compiler). The first build may download dependencies.
This example exercises the report generator with local sample data.
It needs no GitHub account.

```sh
stack --system-ghc --no-install-ghc --lock-file error-on-write test rollout-summary
```

Look for `28/41`, `36/50` and `37/50`. The first count includes only
direct sub-issues. Linking eight completed issues and one open issue changes
both numbers. Closing one more issue changes only the completed count.
The [test](rollout-summary/test/Main.hs) also checks that a repeated link
never counts twice.

For the full local suite, run
`stack --system-ghc --no-install-ghc --lock-file error-on-write test`.
The [continuous integration (CI) workflow](.github/workflows/ci.yml) also
fetches pinned projects, builds independent examples and checks release
archives. See each guide for extra programs and network requirements.

To use a tool elsewhere, follow its Stack example and pin the full Git
commit that passed push CI. Keep the existing repository URL,
`https://github.com/black-belt-badger/haskell-verification-tools.git`.
A rename is deferred because it would require coordinated changes to
consumer configurations, lock files and workflows.

## Reuse the Stack demo CI job

The [Stack demo workflow](.github/workflows/stack-demo-verify.yml) runs
the caller's `ci/verify.sh` and checks tracked Cabal files and the
Stack lockfile for drift. The caller retains its triggers and test policy.
Use read-only contents access and pin the full workflow revision.

~~~yaml
name: CI
on:
  push:
    branches: [main]
  pull_request:
permissions:
  contents: read
jobs:
  offline:
    uses: black-belt-badger/haskell-verification-tools/.github/workflows/stack-demo-verify.yml@FULL_LANDED_SHA
    with:
      ghc-version: '9.10.3'
      stack-version: '3.11.1'
~~~

GitHub displays the called job as `offline / verify`. Check the
required-check configuration when adopting the reusable job.

## Follow one requirement to its evidence

Consider the rule **BEACON-1** — the counter must stay below two. This
identifier is an example for this guide. The model and the test results
are real.

1. At [revision `856ea69`](https://github.com/black-belt-badger/haskell-verification-tools/commit/856ea69e0a13e25df4986a1c2e8003d98433879d),
   [Beacon.qnt](https://github.com/black-belt-badger/haskell-verification-tools/blob/856ea69e0a13e25df4986a1c2e8003d98433879d/checks/quint-consumer/Beacon.qnt)
   starts at zero, increments up to two and resets. The Quint invariant
   `belowTwo` says `level < 2` must hold in every reachable state.
2. The [Haskell example](https://github.com/black-belt-badger/haskell-verification-tools/blob/856ea69e0a13e25df4986a1c2e8003d98433879d/checks/quint-consumer/Main.hs)
   runs TLC, the TLA+ model checker. The weaker rule `inRange` allows zero
   through two. That check finishes with four states generated, three
   distinct and none left to explore.
3. **BEACON-1 fails.** The [recorded run](https://github.com/black-belt-badger/haskell-verification-tools/actions/runs/52813921174/job/163482394423)
   reaches `0 → 1 → 2`. TLC reports `belowTwo` and exits with code 12.
   The test passes because it expects this counterexample and verifies
   both transitions. A missing trace or the wrong invariant fails the test.

To repeat the experiment, follow the
[clean Stack example](quint-tlc/README.md#independent-stack-consumer)
at that revision. The first run downloads the model tools.

The following JSON illustrates how a future requirements report could
connect the same facts for an agent. The runner currently returns the
check result and trace. The example supplies the requirement identifier.

```json
{
  "requirement": "BEACON-1",
  "revision": "856ea69e0a13e25df4986a1c2e8003d98433879d",
  "model": "checks/quint-consumer/Beacon.qnt",
  "invariant": "belowTwo",
  "outcome": "violated",
  "levels": [0, 1, 2],
  "evidence": "https://github.com/black-belt-badger/haskell-verification-tools/actions/runs/52813921174/job/163482394423"
}
```

## Planned work

We want people and agents to be able to trace a requirement to its source
and reproduce a result. The proposed Requirements Management design draws
on three ideas.

- **Event sourcing** keeps an authoritative history of each requirement
  and its changes.
- **Command query responsibility segregation (CQRS)** separates recording
  changes from reading the resulting reports and diagrams.
- **Polyglot persistence** lets each view use storage suited to its queries.
  The original history remains the source for rebuilding the view.

A generated view would record its input revisions. A change to a requirement,
model or build would make the old view stale. Replaying the history and
rerunning the affected checks would refresh it. Missing evidence should stay
visible until a check supplies it.

Ideas under consideration include Liquid Haskell for properties of Haskell
code, [PlantUML diagrams](https://github.com/black-belt-badger/haskell-verification-tools/issues/15)
from build dependencies and observed test sequences, and
[C4 architecture views](https://github.com/black-belt-badger/haskell-verification-tools/issues/16)
from code, builds and deployment definitions. C4 describes software at
four levels of detail, from system context through containers and
components to code. Other proposals cover a
[terminal evidence browser](https://github.com/black-belt-badger/haskell-verification-tools/issues/17)
and [preserving embedded requirements during formatting](https://github.com/black-belt-badger/haskell-verification-tools/issues/24).

Build proposals cover [generating files](https://github.com/black-belt-badger/haskell-verification-tools/issues/48),
[reproducing them from source archives](https://github.com/black-belt-badger/haskell-verification-tools/issues/49),
[shared Stack workflows](https://github.com/black-belt-badger/haskell-verification-tools/issues/51)
and [checking dependency revisions across package managers](https://github.com/black-belt-badger/haskell-verification-tools/issues/52).

See [Contributing](CONTRIBUTING.md) for the Haskell and Bash rules,
the remaining migration work and how to add a tool.
