# Python regression guard

A build script can introduce a Python dependency without adding a
`.py` file. Give `python-guard` the consumer's staged Git tree, its release
archives and a trusted base commit. It reports files and invocations as
JSON Lines. The consumer reviews the baseline in `.python-guard.jsonl`
and decides which exceptions have independent value.

For example, an empty baseline passes when the selected inputs contain
no findings. Stage a new Python script and `check` reports its path and
exits unsuccessfully. The guard reads the Git index, so unstaged edits
are outside this check. It never runs a discovered command or extracts
an archive.

The [tests](test/Main.hs) use local Git repositories and archives after
the initial Stack build. Checking a change also requires the trusted Git
commit to be available locally.

## Run from a clean tools checkout

Use Linux, Stack 3.11.1, GHC 9.10.3 and Git. The tests also use GNU tar. Use
absolute paths for the consumer root and each freshly built archive.

```sh
stack --lock-file error-on-write test python-guard
stack --lock-file error-on-write run python-guard -- \
  inventory "$root" --archive cabal "$sdist" > "$root/.python-guard.jsonl"
```

Run `inventory` once to propose a baseline. Review every row, classify any
exceptions as described below, then stage the file. The guard reads **the
index**, including hidden paths and staged changes. Untracked files, unstaged
edits and submodule contents are outside that snapshot. Stage all intended
changes and use a clean checkout for CI and packaging.

```sh
git -C "$root" add .python-guard.jsonl
stack --lock-file error-on-write run python-guard -- \
  validate "$root" --archive cabal "$sdist"
```

`validate` checks local consistency only. Use it for initial review, then
protect the checked-in policy and the workflow that supplies the following
command. **Run `check` for every subsequent change.**

```sh
stack --lock-file error-on-write run python-guard -- \
  check "$root" "$base_sha" --archive cabal "$sdist" > observed.jsonl
```

- Fetch the trusted target commit into the consumer clone. Use the full
  `github.event.pull_request.base.sha` on PRs and `github.event.before` on
  ordinary pushes to main. Handle the first push as an explicit bootstrap.
  The guard requires a commit object, ignores local Git replacement refs and
  fails on missing objects or policies. Never take the SHA,
  executable or archive selection from unreviewed PR inputs.
- Repeat `--archive LABEL FILE` for each tar or gzip-compressed tar, including
  Stack and Cabal outputs when applicable. Use stable labels such as `stack`
  and `cabal`. Omit the option for Git-only projects. The header protects
  coverage even for archives with zero findings. Keep the full member path,
  including the version directory. Re-review path changes at version bumps.
  The build must bind each label to the correct fresh artifact.
- `check` requires exact counts against the staged policy. Remove or lower the
  corresponding rows when retiring calls. The target policy also caps each
  count and fixes classification and review metadata. Regenerating a baseline
  in a PR cannot authorize additions, replacements or new exceptions. An
  intentional expansion needs the same separate, protected review as initial
  adoption. There is no automatic baseline update or ignore glob.

## Reading the result

Stdout is deterministic UTF-8 JSON Lines. The first object has `version` 1 and
sorted `archives`. Each remaining object has `key`, `count`, `locations`,
`category` and `exception`. Identity is the artifact (Git or archive label),
path, caller kind, phase and normalized invocation. Whitespace between tokens
is folded. Quoted shell programs retain their spacing. Occurrences add up even
on the same line. One-based line numbers help navigation and may move without
using any allowance. Treat output as source material because command arguments
are visible.

`validate` and `check` summarize each artifact separately on stderr, print up
to 20 differences and exit nonzero on any mismatch or input error. A new
`python3 --version` at a previously approved path reports `expected 1, found 2`.
Review both the added and stale keys when a command changes.

| Category | Meaning |
| --- | --- |
| Source / Shipped | Python path or interpreter shebang in Git / in an archive |
| Mandatory | Candidate setup, packaging or verification command |
| Installed | Literal Haskell launch under `app` or `src`, or a mandatory command classified as installed by the adopter |
| Manifest / Documented | Package file declaration / example command |
| Peer / Historical | An individually reviewed independent peer / historical record |

For a reviewed exception, keep the exact key, count and locations. Change
`category` to `Peer` or `Historical` and replace `exception: null` with an object
like this one. All four fields must be nonblank. Record each related launch
and shipped copy separately. The owner evaluates the trigger. Deleting evidence
while retaining its exception always fails.

```json
{
  "owner": "Protocol maintainers",
  "reason": "Independent implementation checks wire compatibility",
  "reproducer": "tools/check-peer --offline",
  "reviewTrigger": "Next wire protocol revision"
}
```

## Coverage and limits

The scanner recognizes Python file extensions, shebangs, shell command
positions (including heredoc launches, quoted `$(...)` and `-c`), Make recipes,
literal Haskell process APIs (including common `env` and `sh -c` wrappers),
Hpack/Cabal file declarations and documented commands. In block-style Actions
workflows it records Python shell setup separately from each `run` that uses
that shell. Step settings override job and workflow defaults.

The scanner skips comments, ordinary SDK prose, binary bodies and Git symlink
targets. It reads regular tar members and rejects unsupported member types.
It does not validate the rest of the distribution manifest or compare Python
program bodies.

These are static heuristics. Caller kind and phase are inferred from syntax
and paths. Trace bootstrap, verification, release and installed examples to
confirm reachability. Rehearse them without Python to expose computed
executables, wrappers, generated commands, transitive tool dependencies and
unusual quoting. Flow-style YAML, aliases and expressions need separate
review. A clean inventory alone cannot establish that these paths run without
an interpreter.

## Reproduction and cost

The test suite creates its own Git history and archives. It covers extra and
replaced calls, attempted baseline expansion, stale exceptions, malformed
policies, missing and changed archives, a reviewed reduction, independent
peers, historical material and harmless SDK references. CI also checks the
pinned SEC/EDGAR checkout and a fresh Cabal archive.

Initial static pilots used `cabal sdist` and the following revisions. Columns
count tracked Python files, Git launch occurrences under `app` or `src`, and
Python files in the archives. Each disposable index passed, rejected the
injected change, then passed again after restoration.

| Checkout | Files | Launches | Shipped | Rejected change |
| --- | ---: | ---: | ---: | --- |
| [Ollama Client](https://github.com/black-belt-badger/ollama-client/tree/da28b67f75e7de270ee1fcad6330a734d1d875bf) | 0 | 0 | 0 | Inline workflow command |
| [SEC/EDGAR API](https://github.com/black-belt-badger/sec-edgar-api/tree/396cb13f53a8564004392e9df41dc1b8e5785a07) | 3 | 0 | 3 | Additional `callProcess` in `ci/Verify.hs` |
| [Hekate](https://github.com/black-belt-badger/hekate/tree/b45c749f5b9c18e4f03d74bfe86180056cdfd41f) | 100 | 3 | 3 | Second identical call in `tools/verify-release` |

Hekate includes client, server, shared and triage archives. These measurements
do not establish consumer acceptance or grant exceptions.

`stack ls dependencies python-guard` on LTS 24.67 listed 78 packages including
the executable and compiler libraries. Comparing with `stack ls dependencies
archive-read-check quint-tlc` adds 49 dependency packages, including Aeson,
tar and zlib. There are no extra snapshot overrides. Only the test suite adds
directory and temporary as direct dependencies.

Keep this executable in a separate verification checkout. Pin the **full
landed commit** after green push CI, record that SHA alongside the consumer
command, and review upgrades explicitly. A consumer can fetch only that
revision and use the repository's own Stack lock without changing an
application library or its published dependencies.

```sh
git init -q "$tools"
git -C "$tools" fetch --depth=1 \
  https://github.com/black-belt-badger/haskell-verification-tools.git "$tools_sha"
git -C "$tools" checkout --detach FETCH_HEAD
test "$(git -C "$tools" rev-parse HEAD)" = "$tools_sha"
stack --stack-yaml "$tools/stack.yaml" --lock-file error-on-write \
  run python-guard -- check "$root" "$base_sha" --archive cabal "$sdist"
```
