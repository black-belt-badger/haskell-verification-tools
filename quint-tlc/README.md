# Quint and TLC runner

Use this library to check a Quint model before exploring its behavior.
Give `typecheckModel` a source path to get typed JSON. For a model check,
compile once, then supply the initial action, next step and invariants
to TLC, the TLA+ model checker. Your project decides which outcomes and
traces satisfy its requirements.

In the [Beacon example](../checks/quint-consumer/Beacon.qnt), a counter
cycles through zero, one and two. The rule `inRange` holds. The stricter
`belowTwo` fails at two. The [consumer](../checks/quint-consumer/Main.hs)
requires exit 12, the named violation and the path `[0,1,2]`. An unrelated
error or missing trace fails the example.

The [artifact tests](test/artifacts/Main.hs) run offline with local
stand-ins after the build. The real example downloads pinned tools on
its first run. Standalone typechecking needs no Java installation.

## Build a consumer

Use Linux x86-64, Stack 3.11.1, GHC 9.10.3, GNU sha256sum and curl on a
cold cache. Compilation and TLC additionally need Java 21 and GNU tar with
gzip. The consuming executable needs the threaded RTS for bounded
subprocess waits (set `ghc-options: -threaded`). The runner needs Linux
`pidfd_open` support (kernel 5.3 or later and the glibc `sys/pidfd.h`
header, available on Ubuntu 24.04). It observes exit without reaping the
leader and signals the owned group before reaping. After the last signal
attempt a separate worker owns the final wait. The caller waits up to two
additional seconds for that result. On cancellation or expiry the worker
continues until the child exits, provided the verifier stays running.
This bound covers reaping only. A failed signal can leave the child alive.
Allow space in the system temporary directory for extracted tools and
traces. `TMPDIR` can point elsewhere.

The runner returns ordinary exit codes and combined output to its caller.
If cleanup or log collection fails, the error includes the command, its
exit status or deadline, secondary errors and available output. Even a
zero exit then fails verification. A separate reader retains diagnostics
if the log is unlinked. Cancellation propagates with its original identity.
At the runner boundary, GHC exception context carries the command,
diagnostics and any secondary failures.

The runner checks removal of each private workspace, download staging
directory and TLC check directory. It can remove read-only extracted
directories. It leaves the shared cache and other sessions alone. If
removal fails after success, the call raises an IO exception naming the
path. If the operation already failed or was cancelled, that exception
stays primary. Inspect its GHC exception context for the cleanup error
and path. A later workspace cleanup may remove a failed check's residue.

Add the following to the verification project's stack.yaml, substituting
the full tested commit from this public repository. The verification executable depends on `quint-tlc`.

```yaml
snapshot: lts-24.67
compiler: ghc-9.10.3
packages: [.]
extra-deps:
- git: https://github.com/black-belt-badger/haskell-verification-tools.git
  commit: '<full commit>'
  subdirs: [quint-tlc]
```

## Standalone typechecking

`Verification.Quint.typecheckModel :: FilePath -> IO TypecheckResult` runs
Quint 0.35.1 with `typecheck --out`. It passes relative source paths from
the caller's working directory, including models with relative imports.
The verified executable, log, Quint home and fresh output live in a private
temporary workspace. No Java, Apalache, TLC or Node installation is needed.
The example selects UTF-8 for filenames and subprocess arguments before
reading command-line options. The library leaves process-wide settings
to the caller and rejects arguments that lose characters in conversion.

`typedJSON` contains the original strict bytes. `typecheckDiagnostics`
contains combined stdout and stderr. Success requires exit zero,
`stage == "typechecking"`, an empty `errors` array, no error message, one
or more named modules with declaration arrays, and the `table`, `types`
and `effects` objects. Each JSON object must have unique keys. For example,
`"errors"` and `"\u0065rrors"` name the same field. A duplicate in either
order fails with the decoded key, command status and captured diagnostics.
Separate objects can use the same keys. The runner checks JSON structure
and the envelope. Consumers still own declaration semantics, fairness,
finite exploration and replay.

Failures raise an IO exception with the source, command status and captured
output. If reading `typed.json` fails, the exception retains the file path
and underlying IO error. A malformed error record rejects the result and
reports its zero-based array index alongside the summary and all readable
explanations. Source locations use one-based lines and columns.
The typecheck deadline is 120 seconds,
separate from the 180-second download and 90-second digest deadlines.
The runner attempts group and workspace cleanup on return or cancellation.

For a clean consumer, copy [Main.hs](../checks/quint-typecheck/Main.hs)
and [quint-typecheck.cabal](../checks/quint-typecheck/quint-typecheck.cabal)
into an empty directory with the `stack.yaml` above. Use the full PR head
for testing and the landed SHA after green push CI for adoption. From
that directory, run the following without Node or Java.

```sh
stack --system-ghc --no-install-ghc build quint-typecheck
tool="$(stack --system-ghc --no-install-ghc path --local-install-root)/bin/quint-typecheck"
echo 'module Example { pure val answer = 42 }' > Example.qnt
"$tool" Example.qnt > Example.json
```

Commit the generated lock and use `--lock-file error-on-write` thereafter.
The example sends JSON to stdout and diagnostics to stderr. Check its
exit status before consuming the redirected file.

### Verification

From a clean tools checkout, run the fast tests and the independent replay.

```sh
timeout -k 5s 240s stack --system-ghc --no-install-ghc --lock-file error-on-write test quint-tlc
./checks/quint-typecheck/replay.sh
```

The replay builds the example against a fresh Cabal source distribution.
Pass the absolute path to a separately built `quint-typecheck` as its
only argument to verify a Git pin instead. The replay needs Git, jq,
network access and Node with npm for the **reference** compiler. It uses
[Hekate's locked Quint 0.35.1 and eight models](https://github.com/black-belt-badger/hekate/tree/b45c749f5b9c18e4f03d74bfe86180056cdfd41f).
Both invocations receive identical relative paths. Compare the original
bytes under `C` and `C.utf8` and require matching type errors on altered
copies. The Haskell process sees only sha256sum on PATH after cold setup.

The [offline regression](test/Main.hs) replays the conflicting error lists
from [#27](https://github.com/black-belt-badger/haskell-verification-tools/issues/27)
with a local stand-in. Run as an unprivileged user so mode-000 files deny
access. A ten-second deadline bounds the diagnostic checks for readable,
missing and unreadable outputs and mixed error records on exit 0 and 23.
The tests also check nested fields and byte-for-byte preservation of
valid output. The duplicate check uses the token stream
from `aeson` (2.2.5.1 in the locked snapshot). The package still has 75
entries in `stack ls dependencies quint-tlc`, including itself.

## Compilation and TLC

`withCompiledModel modelPath callback` checks the Java major version, verifies
Quint 0.35.1 and Apalache 0.62.4 with their pinned SHA-256 digests, and compiles
the source in an isolated session. Name the source file after its Quint
module. The runner checks the extracted jar before compilation and checks
both the jar and the generated TLA module before invoking the callback.
Each must be a readable, nonempty regular file at its expected workspace
path, with no symbolic links. An invalid artifact raises an IO exception
with the command, path and captured output. These checks do not validate
the contents of either file.

The callback may inspect the workspace and endpoint for diagnostics.
Return from it after all checks finish. The runner then cleans up the workspace.

`runCheck model (Check initial step invariants flags)` runs TLC with a fresh
configuration, state directory and JSON trace destination. Use TLC options
such as workers, fingerprint and seed in `flags`; the runner owns the model,
configuration and trace arguments. The returned `Result` contains the actual
exit status, combined stdout/stderr, optional state counts and optional raw
trace bytes. Check the exit code, named invariant, completion/coverage and
project-specific trace before accepting a result. A subprocess timeout or
setup failure raises an IO exception with the failing command and log.

`traceJSON = Nothing` means the trace entry was absent when inspected.
A regular file returns its exact bytes, even if empty or malformed. The
caller must validate the trace before accepting an exit-12 witness.
Directories, FIFOs, symbolic links and other nonregular entries raise an
IO exception. Trace inspection and read errors retain the path, TLC exit
status and combined output alongside the underlying error.

### Independent Stack consumer

From a clean checkout of a commit available on the public Git remote, use
the toolchain above, Git and network access to Stack dependencies and
GitHub releases. Run both commands from the repository root.

```sh
timeout -k 5s 240s stack --system-ghc --no-install-ghc --lock-file error-on-write test quint-tlc
./checks/quint-consumer/replay.sh
```

The first command covers process failures, timeouts and descendant cleanup.
It also runs the offline `artifact-tests` suite. Local stand-ins exercise
the missing module from [#27](https://github.com/black-belt-badger/haskell-verification-tools/issues/27)
and other incomplete outputs with a five-second deadline per case.
Only the complete pair may reach the callback, exactly once.
The same suite runs TLC stand-ins for missing, readable, nonregular and
unreadable traces. Run as an unprivileged Linux user so a mode-000 file
denies access. The outer timeout bounds the entire build and test run.
The cleanup tests have a separate 15-second deadline. They cover a
read-only archive member, success, callback failure and cancellation
with and without parent write permission, a live peer, failed staging
cleanup and failed TLC directory removal.

The [replay](../checks/quint-consumer/replay.sh) copies only the
[threaded executable](../checks/quint-consumer/quint-consumer.cabal),
[checks](../checks/quint-consumer/Main.hs) and [Beacon model](../checks/quint-consumer/Beacon.qnt)
into an empty project. It uses the Stack configuration above with the full
`git rev-parse HEAD` commit. It preserves the snapshot lock, resolves the Git
pin, then builds with `--lock-file error-on-write`. CI tests the PR head
and repeats on the landed commit. For adoption, pin the full landed SHA
after green push CI and commit your verification project's generated lock.
Keep this dependency out of published application libraries.

Each timed pair compiles Beacon twice with distinct endpoints and workspaces.
Both sessions must be live before either proceeds. Each requires `inRange`
to finish with 4 generated states, 3 distinct and 0 queued, then `belowTwo`
to exit 12 with the named violation and levels `[0,1,2]`. The two Beacon
assignments must connect those exact numbered states in order. An unknown
invariant, unrelated exit, incomplete coverage and missing, malformed or
incorrect traces must all fail verification. The replay checks cleanup,
repeats with downloads disabled and finally damages its disposable cached
Quint to check digest rejection. The cache path contains a literal backslash.
Model-specific assertions stay in this example.

Setup time includes Stack resolution and build. The cold pair includes
downloads and the warm pair reuses both assets. Both include compilation,
TLC and cleanup. The locked project has 77 Stack entries, adding only
`async` and the example itself to the library's 75. The two cached assets
occupy about 319 MiB. Allow additional temporary space for two private
copies, extracted distributions and traces.

## Shared cache

Set `QUINT_TOOLS_DIR` to reuse an existing tool cache (the default is
`$XDG_CACHE_HOME/quint-tlc`, normally `~/.cache/quint-tlc`).
Cold runs download Quint from GitHub releases. Only compilation also
downloads Apalache. Cached assets must be regular files. Concurrent cold
runs may download the same asset twice. Each verifies before atomic
publication. Warm runs verify their private copy before executing or
extracting it. On a digest mismatch inspect and remove the bad cache entry
before retrying. Domain fixtures and expectations belong in the consumer.

For adopter CI, key the asset cache by platform and full tools revision,
for example `quint-tlc-linux-x86_64-<full commit>`. Avoid partial-key
fallbacks across revisions. Cache only `quint-linux-amd64` and `apalache.tgz`.
Keep Stack caches separate and discard workspaces and traces after each run.
The independent replay always starts with its own empty cache.
