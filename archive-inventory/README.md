# Archive inventory

A local build can read a file that never made it into the release.
Give `Verification.Archive.Inventory` an independent list of expected files
and one observation for each entry your archive reader decoded. For each
path it compares the SHA-256 digest and, when requested, the executable flag.

For example, the [library example](#use-the-library) expects an executable
`demo-1/run.sh`. A match returns an empty list. Omitting the script reports
`Missing` at that path. The caller chooses the file list and handles input
limits, archive decoding and extraction. The library itself performs no
file I/O.

The [tests](test/Main.hs) run locally after Stack fetches dependencies.
The separate replay below downloads real packages.

## Run the checks

Use x86-64 Linux, GHC 9.10.3, Stack 3.11.1 and Cabal 3.16.1.0.
From a clean checkout with Git, Bash, GNU tar, gzip, coreutils and HTTPS
access to GitHub and the package hosts, run

```sh
stack --system-ghc --no-install-ghc --lock-file error-on-write test archive-inventory
./checks/archive-inventory/replay.sh
```

The first command covers SHA-256 vectors, malformed digest text, unsafe
names, empty inputs, type conflicts, repeated headers and manifest rows,
and 240 input permutations with a fixed report. The second builds a
Cabal source distribution of this library, then compiles a separate Stack
consumer against the unpacked package. The consumer uses only its public
API. No sibling checkout or installation of an application is required.
The package is for internal verification. This repository has no declared
license for the library, so the Hackage distribution check in `stack sdist`
reports `license-none`. The replay uses `cabal sdist` and does not publish.

## Use the library

A caller selects its files and supplies **full archive paths**, including
the expected package prefix. Keep one row per expected file and one
observation per decoded header. Build the two lists independently.
For example, after bounding and reading a candidate into a strict byte
buffer, a caller can check a recorded digest before decoding that buffer.

```haskell
import qualified Data.ByteString as B
import Verification.Archive.Inventory

verify :: SHA256 -> B.ByteString -> B.ByteString
       -> (B.ByteString -> IO [Member]) -> IO [Problem]
verify recorded raw sourceBytes readMembers =
  case checkDigest "demo-1.tar.gz" recorded raw of
    [] -> do
      entries <- readMembers raw
      let expected = [Expected "demo-1/run.sh" (sha256 sourceBytes) (Just True)]
      pure (compareInventory expected entries)
    problems -> pure problems
```

- Parse the caller's ledger separately. Require one unambiguous entry for
  the intended artifact. `parseSHA256` accepts exactly 64 ASCII hex digits
  in either case. Hash the original compressed bytes for an archive ledger
  and the exact uncompressed file bytes for a member. Obtain expected
  digests from a trusted source independent of the candidate.
- Validate a manifest path with `validPath` **before** joining it to a
  trusted source root. The caller must enforce file types, containment
  through parent directories, decoding, header validity, byte and entry
  limits and its own extraction policy. Never follow links to gather
  member bytes. Map all unsupported kinds, including links, to `Unsupported`.
- Construct `Regular path (sha256 body) executable` using the archive mode.
  Use `Nothing` on an expected file to skip the flag comparison, or
  `Just True` / `Just False` to enforce it. The caller chooses which bits
  count and separately checks any other permissions. Keep the original
  validated observations for staging.
- Paths are relative and slash-separated. Empty components, dot segments,
  backslashes, colons, control characters and surrogates are rejected.
  Only directory headers may have one trailing slash. They may describe
  ancestors of expected files. Missing directory headers are fine.
  Paths are case-sensitive, without Unicode normalization.
- Reject any nonempty result. `Problem` reports the path and reason,
  with expected values before observed ones. Empty inventories fail.
  A repeated path has no winning entry. `B.putStr (renderReport problems)`
  writes sorted ASCII bytes with escaped names, including embedded newlines.

## Fixture evidence

The replay script exports two fixed public inputs into temporary directories.

| Caller | Independent expectations | Cases |
| --- | --- | --- |
| [Ollama API](https://github.com/black-belt-badger/ollama-api/tree/078bd703d7edaa201a6cbd193e6a24f16ae9fca9) | Cabal source listing and original files, with Stack run on a separate copy | 85 files each in Stack and Cabal, including hidden files and different directory records |
| [Hekate](https://github.com/black-belt-badger/hekate/tree/b45c749f5b9c18e4f03d74bfe86180056cdfd41f/packaging/inventory) | Four checked-in inventories and original source bytes | Shared 14, client 11, server 12 and Triage 11 files |

Each archive passes its source comparison and an independent GNU
`sha256sum` check. The fixture accepts GNU text and binary markers for its
unescaped paths. It rejects malformed rows and requires exactly one digest
per requested archive even when markers differ. The replay also rejects
changed compressed bytes, missing or changed files, duplicates, FIFOs,
symbolic and hard links, unlisted files and traversal. It rewrites and
rereads the tar for member controls. Triage's executable checkout script
ships without execute bits. A second fixture gives its non-executable
peer mode `02011`. Both strict mismatches are detected and the archive
flag can be used independently of checkout permissions.

The fixture reader caps compressed input at 1 MiB and expanded data at
4 MiB, accepts at most 256 entries and extracts no candidate members.
The script compares the complete reports under `C` and `C.UTF-8`, including
non-ASCII names. These fixtures exercise comparison only. Adopters retain
their existing reader, staging, documentation and application tests.

## Pin and cost

After successful push CI on the landed tools commit, add this entry to
the consumer's tools-only Stack project. Replace the placeholder with the
full **landed** commit from that run, build the consumer and commit its
generated Stack lock. Depend on `archive-inventory` in the verification
component alone. The pending PR head is suitable for testing only.

```yaml
extra-deps:
  - git: https://github.com/black-belt-badger/haskell-verification-tools.git
    commit: <full-40-character-landed-commit>
    subdirs: [archive-inventory]
```

On LTS 24.67, `stack ls dependencies archive-inventory` lists 20 packages
including this library and compiler packages. The direct dependencies are
base, bytestring, containers, filepath and cryptohash-sha256. Compared
with the project at `3343d41ea514df9a37af570ab24595cf23b74a38` the only
additional external package is cryptohash-sha256 0.11.102.1. Tar and zlib
are dependencies of the example consumer. The library has no Quint,
process-runner or application dependencies.
