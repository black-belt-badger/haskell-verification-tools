# Arkalos Quint runner

Use this tools-only Haskell library to compile a Quint model once and run
several TLC configurations against it. The model owner selects the invariants
and decides whether the observed result is the expected one.

## Build a consumer

Use Linux x86-64, Stack 3.11.1, Java 21 on PATH, curl, GNU tar with gzip,
and sha256sum. The consuming executable needs the threaded RTS for bounded
subprocess waits (set `ghc-options: -threaded`). Allow space in the system
temporary directory for extracted tools and traces; TMPDIR can point elsewhere.

Add the following to the verification project's stack.yaml, substituting
the full tested commit from this public repository. The verification executable depends on `arkalos-quint`.

```yaml
snapshot: lts-24.67
packages: [.]
extra-deps:
- git: https://github.com/black-belt-badger/haskell-verification-tools.git
  commit: '<full commit>'
  subdirs: [arkalos-quint]
```

## Use the runner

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

Set `QUINT_TOOLS_DIR` to reuse an existing tool cache (default:
`$XDG_CACHE_HOME/arkalos-quint`, normally `~/.cache/arkalos-quint`).
Cold runs download from the two projects' GitHub releases. Concurrent cold
runs may download the same asset twice. Each verifies before atomic
publication. Warm runs verify their private copy before executing or
extracting it. On a digest mismatch inspect and remove the bad cache entry
before retrying. Domain fixtures and expectations belong in the consumer.
