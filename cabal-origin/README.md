# Cabal origin verification

Did the test use the library you just edited? Give this library Cabal's
build plan, the project root and the package source you expect. It can
trace a dependency to its origin and check installation records and files
against independent expectations.

For example, the [checkout check](#project-checkouts-and-build-styles)
resolves a relative path from the project root. A match returns the
verified origin. A different checkout with the same package name and
version fails. A plan alone cannot confirm which files were installed.

The caller supplies trusted revisions, component boundaries and the
expected package graph. The [local tests](test/Main.hs) run offline once
Stack has the dependencies. The installation replay also fetches real
projects and packages.

## Run from a clean checkout

Tested on x86-64 Linux with Stack 3.11.1, GHC 9.10.3, cabal-install
3.16.1.0 and its Cabal 3.16.1.0 library. The replay needs Bash, GNU tar,
gzip, Git, coreutils and public HTTPS access. Use a secure Hackage index
containing the 2026-12-23T20:56:35Z snapshot.

```sh
stack --system-ghc --no-install-ghc --lock-file error-on-write test cabal-origin
cabal update
./checks/cabal-origin/replay.sh
```

The first command runs local tests including every truncated prefix of a
sample plan, cancellation before EOF, duplicate JSON keys, ambiguous
components, conflicting revisions, invalid graphs and file substitutions.
The checkout regression has a five-second deadline. It compares missing
paths and a 300-character component against a direct filesystem lookup
on both sides of the comparison.
The replay builds both library sdists with Cabal and a separate, locked
Stack consumer. It prints a temporary directory containing the original
plans, store receipts and logs. Keep that directory for diagnosis or
remove it after inspection. CI retains the evidence for seven days.

### Fixture coverage

The [fixture script][cabal-origin-fixtures-sh] exports exact
public revisions and asks Cabal to generate complete plans. The
[external caller][cabal-origin-main-hs] checks them against
independent expectations. No sibling checkout or application dependency
is needed. No Python program is run.

| Input | Evidence |
| --- | --- |
| [Ollama Demo](https://github.com/black-belt-badger/ollama-demo/blob/ca6f95efc8d20a44f800bfa1f03cccb8a7796c8a/ci/archive-inputs.json) | Release and same-version API replacement plans. Check build-tool and library edges, archive path, source and descriptor digests. Reject a stale release, a changed archive and a changed descriptor. |
| [SEC filing-replay](https://github.com/black-belt-badger/sec-edgar-client/tree/061e63193e21484027085b337c7b46586a2c84af/examples/downstream) | Signed repository and Git plans. Check public, private and transitive dependencies, shared origins, exact commits and source digests. Reject wrong revisions and digest substitutions. |
| [SEC Demo](https://github.com/black-belt-badger/sec-edgar-demo/blob/e16362cafa19152b49a1c23ca4ab2306513f94f1/ci/verify_install.py) | Install plan for a local sdist. Check both library and executable against staged bytes and independent release pins. Reject correct bytes at the wrong path. |
| [Small external installation][cabal-origin-probe] | Build and install a library and executable in a new store. Run the copy from an empty directory. Check both receipts and binary bytes. Reject missing, truncated, repeated, changed and stale evidence. |

The five application plans use Cabal dry runs. The small installation
executes a real build. Full application builds, package-specific checks
and Python retirement remain with the adopters.

## Use from Stack

Pin both subdirectories at one immutable tools commit. Use a PR head
only for testing. After merge use the full commit from successful push
CI, regenerate the consumer lock and commit it. Depend on `cabal-origin`
in the verification component.

```yaml
extra-deps:
  - git: https://github.com/black-belt-badger/haskell-verification-tools.git
    commit: <full-40-character-tools-commit>
    subdirs: [archive-inventory, cabal-origin]
```

```haskell
import Verification.Cabal.Plan
import Verification.Cabal.Origin

checkLibrary :: FilePath -> FilePath -> FilePath -> SHA256 -> IO Receipt
checkLibrary planFile compilerStore archive expectedDigest = do
  plan <- readPlan planFile
  (library, _) <- either fail pure (select plan "origin-probe" "lib")
  _ <- verifyOrigin library "1.0" (FromArchive archive expectedDigest)
  verifyReceipt compilerStore plan (unitId library)
```

Supply the exact archive path expected in the plan. For `cabal install`
this may be a staged file under the build directory. Compute the expected
digest independently from the original candidate. Pass the selected
compiler's store directory, e.g. `store/ghc-9.10.3-1be3` on the test host.
Use `verifyBinary` with the intended output root, then `verifyFile` to
compare an installed copy or data file with a known digest.

### Project checkouts and build styles

Use `readPlanAt projectRoot planFile` or `decodePlanAt projectRoot bytes`
when Cabal records relative checkouts. Supply the absolute directory
containing the project file. Only local checkout paths can be relative.
`readPlan` and `decodePlan` still require absolute paths. The decoder
anchors paths without filesystem IO. Check each selected directory with
`verifyOrigin` and an independently expected path.

If either lookup fails, `verifyOrigin` propagates the original IO error
with the failing path. For example, use `isDoesNotExistError` and
`ioeGetFileName` to identify a missing checkout. An ordinary file fails
the directory check. Two existing directories must resolve to the same
canonical path, so a symbolic link to the expected directory is valid.

```haskell
checkCheckout :: FilePath -> FilePath -> FilePath -> IO Origin
checkCheckout root file expected = do
  plan <- readPlanAt root file
  (library, _) <- either fail pure (select plan "hekate-client" "lib")
  verifyOrigin library "0.1.0.0" (FromCheckout expected)
```

`buildStyle` returns `Just Global`, `Just Local` or `Just Inplace` for
configured units and `Nothing` for pre-existing units. Inspect `origin`
separately. For example, a Hackage unit can have a local build style.
`storeUnit u` still tests for a global build. Tests that previously
updated the Boolean field can now use `u { buildStyle = Just Local }`.

The [external Hekate consumer][hekate-main-hs]
uses a joint plan produced by `./tools/verify-release package "$evidence"`
at [Hekate f5d9157](https://github.com/black-belt-badger/hekate/tree/f5d91574049de275b1016fc0dad6134c081a8ef3).
With `jq` installed, run this from a clean tools checkout at a published
commit, passing the absolute path to the saved plan.

```sh
./checks/cabal-origin/hekate/replay.sh "$evidence/joint-plan.json"
```

The script pins both libraries to the checkout's full Git revision in
a fresh Stack project. It checks the Hekate local package set with
in-place and local builds of the same Hackage dependency. It also
compares absolute and relative spellings of three temporary checkouts
from a directory containing decoys. Missing and misdirected checkouts
must fail verification.

## Contract and limits

- `decodePlan` accepts strict JSON for the tested Cabal 3.16 plan family.
  It requires compiler ID and ABI, architecture, OS and configured unit
  styles. Unit IDs must be unique and dependency references must form
  an acyclic graph. Library edges must resolve to units with libraries
  and build-tool edges to units with executables. Configured rows can
  describe one named component or a map of components. Pre-existing units
  supply graph edges only.
  Unknown source kinds, conflicting evidence for one package/version
  and unsupported shapes fail. Unrelated metadata such as flags is ignored.
- `select` requires one match across all versions. Inspect `depends` and
  `exeDepends` separately for direct edges. `closure` follows both types
  of edge across all components of each unit and excludes the root.
- `verifyOrigin` resolves local paths, requires existing directories or
  regular archives and hashes the actual tarball. For Git it checks
  location and full commit. For Hackage it checks the exact secure-repo
  URI, source digest and selected Cabal descriptor digest. Both HTTP
  and HTTPS spellings of the official signed repository are recognized.
  Cabal owns index authentication. Verify cached or bundled bytes with
  `verifyFile` when needed. A revised descriptor may differ from the
  bundled one. Keep revision policy and independent lock checks local.
- `verifyReceipt` requires a global store unit. It checks a single library,
  sublibrary or executable against its package, component, compiler ID,
  ABI, platform, source and dependency IDs. Use the actual plan ABI when
  selecting the store directory. Two builds of the same GHC version can
  have different ABIs.
  It also checks the SHA-256 suffix of the unit ID against the entire
  `cabal-hash.txt` on this Linux layout. In-place units, multi-component
  receipts and shortened store IDs are outside this contract.
- Use fresh plans from trusted build commands and a quiescent store.
  The caller controls input sizes and lifetime. Reads are strict. IO
  errors and cancellation propagate. A receipt records build inputs.
  Check the resulting files and run the installed application separately.

On LTS 24.67, `stack ls dependencies cabal-origin` lists 75 packages
including compiler packages and the library. It adds no external package
to the tools project at `6e66442616e7de683e940383cbc507fd67f1ae51`.
It reuses the SHA-256 implementation from `archive-inventory`.

[cabal-origin-fixtures-sh]: https://github.com/black-belt-badger/haskell-verification-tools/blob/856ea69e0a13e25df4986a1c2e8003d98433879d/checks/cabal-origin/fixtures.sh
[cabal-origin-main-hs]: https://github.com/black-belt-badger/haskell-verification-tools/blob/856ea69e0a13e25df4986a1c2e8003d98433879d/checks/cabal-origin/Main.hs
[cabal-origin-probe]: https://github.com/black-belt-badger/haskell-verification-tools/tree/856ea69e0a13e25df4986a1c2e8003d98433879d/checks/cabal-origin/probe
[hekate-main-hs]: https://github.com/black-belt-badger/haskell-verification-tools/blob/39f4ef00e091f7afc75f0373ae036c316d2ab9da/checks/cabal-origin/hekate/Main.hs
