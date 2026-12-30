# Public GitHub rollout summaries

Which parts of a rollout are complete, and which claims still need
evidence? Give `rollout-summary` a public GitHub tracker URL. It returns
a Markdown or JSON report of direct sub-issues, related references and
push checks on the commits that closed issues.

The [offline example](test/Main.hs) starts with 28 of 41 items completed.
Linking nine more issues changes the result to 36 of 50. Checking the old
Markdown with `--check` now fails with `Stale rollout summary`. A mention
alone never changes the count.

Live reports require authenticated GitHub CLI access. A successful build
of a shared tool cannot prove another project has adopted it. The tracker
owner decides which relationships to change and whether to publish a report.

## Run from a clean checkout

Use Stack 3.11.1, GHC 9.10.3 and a UTF-8 locale. The first build can fetch
packages. The five-second test suite uses synthetic GraphQL responses and
needs no GitHub account or network. The live commands need GitHub CLI
(`gh`) authenticated to github.com with read access to public issues,
pull requests, commits, checks and Actions runs. Use a public-only
identity in CI. No write permission is needed.

```bash
set -euo pipefail
IFS=$'\n\t'
tracker=https://github.com/black-belt-badger/black-belt-badger/issues/27
stack --system-ghc --no-install-ghc --lock-file error-on-write test rollout-summary
tool="$(stack --system-ghc --no-install-ghc path --local-install-root)/bin/rollout-summary"
"$tool" "$tracker" > candidate.md
"$tool" --json "$tracker" > candidate.json
"$tool" --check candidate.md "$tracker"
```

Each command makes a fresh observation. Check mode compares the entire
Markdown file and returns nonzero on drift. A stale report prints
`Stale rollout summary` on stderr. A missing file, unavailable API,
bad response, pagination failure or inconsistent counts also fails.
Write to a temporary file and publish only after success. Redirecting
straight to a published file would truncate it before the check runs.

## How to read the report

- GitHub counts closed direct children, including closures as not planned.
  The report splits those two outcomes. Reopened issues count as open.
  A child of a child stays under its own parent. Repeats use the GitHub
  node ID and count once. JSON exposes `nativeClosed`, `completed`,
  `notPlanned`, `open`, `total`, `children` and `references`.
- Full github.com issue URLs in the description and public issue
  cross-references are leads for review. A release discussion may mention
  the tracker without belonging to the rollout. The report flags other
  parents and nested work. It recognizes the ledger's single-link rows
  ending in `· open` or `· closed`. It does not interpret prose, short
  references or pull requests as issue status labels.
- For a completed issue, follow the last closing event to a merged public
  pull request and its merge commit. Only Actions push suites on that
  exact SHA qualify. All observed push suites must succeed to show green.
  Missing evidence, pending runs and non-successes remain visible.
  Manually closed work can lack a closing PR. The tool cannot infer which
  workflows a consumer requires or prove adoption from an upstream merge.
- Keep private work separate. The report emits canonical public links,
  states and evidence, omitting raw descriptions, titles, IDs and API
  errors. A nonpublic direct child, partial response or change in the
  tracker header during collection prevents publication. GitHub does
  not provide an atomic snapshot across repositories. Rerun after changes.
  The collector uses 25 rows per page with at most 101 pages per connection,
  100 check suites per commit, 30 seconds per request and 180 seconds overall.
  Exceeding these bounds fails the report.

## Refresh in the tracker owner's CI

Run the pinned command on a schedule and on manual dispatch. For example,
use the following triggers in the consumer's existing read-only Stack job.

```yaml
on:
  schedule:
    - cron: '17 */6 * * *'
  workflow_dispatch:
permissions:
  contents: read
  issues: read
  pull-requests: read
  actions: read
  checks: read
```

Pass a read-only GitHub credential to `gh` through `GH_TOKEN` in the
collection step. Check that it can read the public sibling repositories.
A schedule picks up changes in other repositories even when the tracker
itself receives no push. Compare a separate generated Markdown file with
`--check`. On drift, produce a fresh candidate for owner review. Keep
handwritten notes and historical evidence in separate files or issue text.
Do not publish partial output or automatically edit issue relationships.

## Regression example

The offline fixture starts at 28/41. Eight completed references and one
open reference appear outside the total. Linking the nine adds exactly
eight completions and changes the count to 36/50. Closing the last one
changes only the numerator to 37/50. Reversing API order produces the
same Markdown and JSON. The fixture also tests a duplicate link, two stale
labels, an unrelated mention, an inaccessible reference, a conflicting
parent and green CI on the wrong SHA.

At 18:13 UTC on 30 December 2026 a read-only comparison with
[BBB #27](https://github.com/black-belt-badger/black-belt-badger/issues/27)
found 37 completed and 13 open direct children. GitHub agreed. The nine
relationships were already present and [Ollama API #173](https://github.com/black-belt-badger/ollama-api/issues/173)
had since closed. Its push suite was still pending at observation time.
The report kept four other references outside the count and flagged
the outdated open labels for tools #8 and #9.
