# Quint and TLC runner

Use this tools-only library to obtain typed Quint JSON or compile a model
once and run several TLC configurations against it. Model owners interpret
the IR, select invariants and decide whether results match their expectations.

## Build a consumer

Use Linux x86-64, Stack 3.11.1, GHC 9.10.3, GNU sha256sum and curl on a
cold cache. Compilation and TLC additionally need Java 21 and GNU tar with
gzip. The consuming executable needs the threaded RTS for bounded
subprocess waits (set `ghc-options: -threaded`). Allow space in the system
temporary directory for extracted tools and traces; TMPDIR can point elsewhere.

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
and `effects` objects. This checks the envelope only. Consumers still
own declaration semantics, fairness, finite exploration and replay.

Failures raise an IO exception. Quint errors written only to JSON include
the first available source location with one-based line and column.
The typecheck deadline is 120 seconds,
separate from the 180-second download and 90-second digest deadlines.
The process group and workspace are cleaned up on return or cancellation.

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
stack --system-ghc --no-install-ghc --lock-file error-on-write test quint-tlc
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

JSON validation adds `aeson` (2.2.5.1 in the locked snapshot). The output
of `stack ls dependencies quint-tlc` grows from 26 to 75 entries, including
the package itself. The full tools checkout remains at 109 entries.

## Compilation and TLC

`withCompiledModel modelPath callback` checks the Java major version, verifies
Quint 0.35.1 and Apalache 0.62.4 with their pinned SHA-256 digests, and compiles
the source in an isolated session. Name the source file after its Quint
module. The callback may inspect the workspace and endpoint for diagnostics;
return from it after all checks finish. Workspace files are removed on exit.

`runCheck model (Check initial step invariants flags)` runs TLC with a fresh
configuration, state directory and JSON trace destination. Use TLC options
such as workers, fingerprint and seed in `flags`; the runner owns the model,
configuration and trace arguments. The returned `Result` contains the actual
exit status, combined stdout/stderr, optional state counts and optional raw
trace bytes. Check the exit code, named invariant, completion/coverage and
project-specific trace before accepting a result. A subprocess timeout or
setup failure raises an IO exception with the failing command and log.

## Shared cache

Set `QUINT_TOOLS_DIR` to reuse an existing tool cache (the default is
`$XDG_CACHE_HOME/quint-tlc`, normally `~/.cache/quint-tlc`).
Cold runs download Quint from GitHub releases. Only compilation also
downloads Apalache. Cached assets must be regular files. Concurrent cold
runs may download the same asset twice. Each verifies before atomic
publication. Warm runs verify their private copy before executing or
extracting it. On a digest mismatch inspect and remove the bad cache entry
before retrying. Domain fixtures and expectations belong in the consumer.
