# How two repository families verify a release

Start with the exact source a consumer should encounter. A Client can build
against a Git checkout while its published Demo uses Hackage. Record both
decisions. A matching version string alone cannot distinguish them.

These examples use the **30 December 2026 release records**. The archive
tests below use separately pinned reviewer source. They do not publish
packages, change consumer pins or run a live service.

## SEC/EDGAR

1. **API archive.** The [Client Stack plan](https://github.com/black-belt-badger/sec-edgar-client/blob/c66e53e226e8e8f0eec70466f491208ae90690a0/stack.yaml)
   selects the API 0.1.3.0 tarball. Its SHA-256 is
   `9172111b064d5c3c762634e81c3ddc06e2256e19f08bc7ac5cfc6b5515eb9a82`.
   Compare the downloaded bytes with that pin. The Client owner supplies
   the required files and the expected public API.
2. **Client installation.** Build from the reviewed Client archive in a
   fresh store. For a signed-index install use the independent archive and
   Cabal descriptor hashes for both libraries from the [release record](https://github.com/black-belt-badger/sec-edgar-api/issues/76#issuecomment-8235929620).
   Both libraries are 0.1.3.0 revision 0. Select the intended components,
   check the Client's dependency on that API unit, and verify installed
   receipts against the plan. Reject a local checkout substituted for a
   published unit, even at the same version.
3. **Original Demo.** The [Demo plan](https://github.com/black-belt-badger/sec-edgar-demo/blob/4e9a42a17911d536bac64ad2f6f06bbe0a74d3c5/stack.yaml)
   pins both library revisions. The Demo itself is 0.1.1.0 revision 3.
   [Its installation check](https://github.com/black-belt-badger/sec-edgar-demo/blob/4e9a42a17911d536bac64ad2f6f06bbe0a74d3c5/ci/VerifyInstall.hs)
   checks the staged Demo archive, installed units and fixture. Run the
   installed executable from outside the checkout. The Demo owns the filing
   result and exit status. The older 0.1.0.0 filing replay in our
   [Cabal fixtures](../cabal-origin/fixtures.sh) is historical evidence.
4. **Brick Demo.** The filing UI owns its tasks, terminal behavior and
   `filings.tui.yaml`, `filings.scxml`, `guide.md` and `bindings.json`.
   Its [field test](https://github.com/black-belt-badger/sec-edgar-brick-demo/issues/76)
   is a separate adoption decision. The original CLI release proves no UI behavior.

## Ollama

1. **API archive and development pin.** For a published install check the
   API 0.1.3.0 archive against
   `82e4d4c321d8182dc9939a942cbc789d85537b2bc19a8bd97284ede10ac62ac4`.
   The [Client Stack plan](https://github.com/black-belt-badger/ollama-client/blob/70c5df988f7b086580b3d67962ba77383c051d24/stack.yaml)
   instead selects the API Git commit `fb718dbacd25f9a1ae3507c7bc15da5aafd61962`.
   Check the repository and full revision in the lock and resolved build.
2. **Client installation.** The [release record](https://github.com/black-belt-badger/ollama-api/issues/177#issuecomment-8235930094)
   supplies independent source and descriptor digests for Client 0.1.1.0
   revision 0 and API 0.1.3.0 revision 0. Verify the selected units and
   installed dependencies in a fresh store, then run the packaged consumer.
   The [Client verifier](https://github.com/black-belt-badger/ollama-client/blob/70c5df988f7b086580b3d67962ba77383c051d24/tools/verification/VerifyRelease.hs)
   owns the grammar and codec expectations. The API owns stream framing.
3. **Original Demo.** Its [Stack plan](https://github.com/black-belt-badger/ollama-demo/blob/8e1c22569f0319f4a19ff5536d8cd230ffa7c1d9/stack.yaml)
   pins Client `5ae4cdf13c9db6b8bcf633b700b58c2f6c2d4728` and the API
   commit above. The published Demo is 0.1.1.1 revision 1. That revision
   changed a dependency bound without changing the source archive.
   Reject a stale descriptor even if the tarball matches. Run the installed
   catalogue offline and compare the expected workflows.
4. **Brick Demo.** The chat UI owns the `chat.tui.yaml` and `chat.scxml`
   models, guide, bindings and [complete versus incomplete replay](https://github.com/black-belt-badger/ollama-brick-demo/issues/70).
   It can advance its player and generator pin independently of the filing UI.

## Run the archive comparison

Use Linux, GNU tar and coreutils, Stack 3.11.1 and GHC 9.10.3. From the
repository root, prepare the binaries once with Git and network access.
[Preparation](prepare.sh) fetches four exact revisions, compares each
API/Client pair byte-for-byte, and compiles the [same test](Main.hs)
against each family's unchanged `SourceArchive` module in separate directories.
A difference within a pair stops preparation for review.

```bash
work=$(mktemp -d)
./checks/families/prepare.sh "$work"
```

These two commands can now run offline. Keep the executable names, which
select the expected results. Each successful run prints 18 PASS lines.

```bash
timeout -k 5s 90s "$work/sec-edgar"
timeout -k 5s 90s "$work/ollama"
```

| Source archive case | SEC/EDGAR | Ollama |
| --- | --- | --- |
| 128 regular files, then 129 | Accept both | Reject 129 |
| 128 files plus 128 directory headers, then one more directory | Accept 256, reject 257 | Same |
| Owner-executable regular file | Reject | Accept and preserve execution permission |
| Compressed input | Accept through 33 MiB | Accept through 8 MiB |
| Expanded TAR and individual file | 32 MiB and 16 MiB inclusive | Same |
| Missing member, changed byte, duplicate path or truncated gzip | Reject before staging | Same |
| FIFO with an incomplete gzip prefix and no EOF | Cancel | Cancel |

Each generated case has a 15-second deadline. The pipe read has 500 ms.
The tests write a source tree and declare its file list independently of
the TAR headers. They compare staged names, bytes and executable flags.
For a rejection they require the expected diagnostic and no staging directory.
Gzip comments vary compressed length independently of expanded length.
Zero padding varies expanded length. Each byte limit has an exact and a
one-byte-over control. These are source-package policies. Ollama's separate
documentation limits do not apply.

Keep the [nine measured SEC/EDGAR read cases](../../archive-read-check/README.md)
as well. The comparison above tests verdicts, while the read harness counts
bytes consumed from regular files and pipes. For a hosted comparison record
the checkout SHA, toolchain, cache state, wall time and sum of job durations.
Compare equivalent workloads. Repeating a fixture with prepared binaries
does not measure a cold dependency install.

## What to share

| Shared capability | What the repository still supplies |
| --- | --- |
| [Archive inventory](../../archive-inventory/README.md) and read measurements | An independent manifest, trusted digest, budgets and mode policy. Decoding and staging still live in the two reviewers. See [#66](https://github.com/black-belt-badger/haskell-verification-tools/issues/66). |
| [Cabal origin](../../cabal-origin/README.md) | Source kind, plan root, component edges, release revisions, expected receipts and final executable assertions. Use `FromArchive` for a staged local tarball and `FromHackage` for an indexed dependency. |
| [Haddock bundles](../../haddock-bundles/README.md) | Intended module set, private pages, required sections and permitted external links. Check the unpacked source and paired rendered bundles independently. |
| [Quint](../../quint-tlc/README.md), [interactive processes](../../interactive-process/README.md) and [Python guard](../../python-guard/README.md) | Models, protocol verdicts, terminal tests and reviewed migration exceptions. [Rollout summaries](../../rollout-summary/README.md) report adoption from GitHub relationships. |

Two publication checks remain separate. The released SEC/EDGAR Client
policy omitted the API's exposed `SEC.Edgar.Submission` while the
[checkout policy](https://github.com/black-belt-badger/sec-edgar-client/blob/c66e53e226e8e8f0eec70466f491208ae90690a0/ci/haddock/policy.json)
includes it. Compare the selected public component with policy before
packing ([#67](https://github.com/black-belt-badger/haskell-verification-tools/issues/67)).
Then resolve links from the anonymous rendered page. Three published
Client README links led to 404s although the Markdown shipped. Check the
final revision and HTML anchor even for a 200 response
([#68](https://github.com/black-belt-badger/haskell-verification-tools/issues/68)).

## Build and adoption boundaries

Both library families use LTS 24.67 and GHC 9.10.3 by default. Their
[SEC/EDGAR](https://github.com/black-belt-badger/sec-edgar-client/blob/c66e53e226e8e8f0eec70466f491208ae90690a0/ci/Verify.hs)
and [Ollama](https://github.com/black-belt-badger/ollama-client/blob/70c5df988f7b086580b3d67962ba77383c051d24/tools/verification/VerifyRelease.hs)
library plans also cover GHC 9.2.8, 9.4.8, 9.6.7, 9.8.4, 9.12.4 and 9.12.5.
Keep those locks, compiler matrices, PR head and merge checks, signed-index
installs and upgrade schedules with each consumer. This comparison runs
only on the default plan.

At the four reviewer pins, Cabal 3.16.1.0 produced 82 and 99 files for
SEC/EDGAR API and Client, and 85 and 61 for Ollama API and Client. These
are observations, not permanent limits. For each checkout, capture
`cabal sdist --list-only` before unpacking. Strip the leading `./` from
each path. Run `againstSource` with that manifest, the archive's package
root and the clean checkout, then `stageArchive` into an empty directory.
Repeat the comparison against the staged package root with the original
manifest. Removing the package's Cabal file from a copy of each tarball
failed with the missing path before staging. SEC/EDGAR includes its
reviewer in the archive. Ollama runs its reviewer from the checkout.

[Workflow #51](https://github.com/black-belt-badger/haskell-verification-tools/issues/51)
fits the two Brick starter jobs. A caller supplies GHC and Stack versions,
triggers and read-only permissions. The proposed job runs the caller's
fixed verification script and checks tracked Cabal and lock drift.
It cannot replace the library matrices or domain checks. Keep
[generation](https://github.com/black-belt-badger/haskell-verification-tools/issues/48),
[sdist replay](https://github.com/black-belt-badger/haskell-verification-tools/issues/49)
and [Stack/npm pin comparison](https://github.com/black-belt-badger/haskell-verification-tools/issues/52)
independent. Both Brick adoptions remain parked.

For a migration, link the consumer issue to the shared implementation and
pin the full commit after green push CI. Run the same positive and negative
cases from a clean checkout and its unpacked source archive. Remove a
required member and require a named refusal. Keep adoption decisions in
[SEC/EDGAR #74](https://github.com/black-belt-badger/sec-edgar-api/issues/74)
and [Ollama #175](https://github.com/black-belt-badger/ollama-api/issues/175)
with [Ollama #178](https://github.com/black-belt-badger/ollama-api/issues/178)
following the [SEC/EDGAR pilot](https://github.com/black-belt-badger/black-belt-badger/issues/66).
