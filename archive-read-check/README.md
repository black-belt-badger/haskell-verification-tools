# Archive read verification

A reviewer can reject a large archive after reading far more than it
needs. The `check-archive-reads` command measures how much the SEC/EDGAR
reviewer reads from a regular file and a named pipe. It expects that
reviewer's command interface. The reviewer owns the rules for accepting
and staging a package.

A passing run ends with `9 cases completed, 0 I/O budget mismatches`.
For example, the reviewer should accept the exact limit. For a pipe with
127 additional bytes it may read one extra byte to detect the excess.
Consuming the remaining 126 would fail the test.

The [CI example](../.github/workflows/ci.yml) fetches a pinned checkout and
builds the reviewer, archive and inventory. With those inputs prepared,
the command runs offline. It compiles the bundled read counter with `cc`
and uses GNU `sha256sum` for the archive digest.

## Run the checks

Run on Linux with Stack 3.11.1, GHC 9.10.3, a C compiler and GNU coreutils.
Use a compiled SEC/EDGAR `ci/ReviewArchive.hs`, its source checkout, and
the Cabal source archive and file inventory generated from that checkout.

```sh
stack --lock-file error-on-write run check-archive-reads -- \
  "$reviewer" "$source_root" "$archive_top" "$inventory" "$archive"
```

The five arguments match the original SEC/EDGAR Python verifier.
`archive_top` is the package-version directory inside the source archive.
Generate the inventory with `cabal sdist --list-only`.

The harness checks exact-limit acceptance, oversized regular files and
FIFOs, and existing destinations through both review entry points. It
also checks the private-copy bad-digest refusal. The regular-file probe
measures libc reads and the descriptor offset at close. The FIFO test
counts the unread tail independently. At 33 MiB plus a 127-byte tail,
the reader may consume one extra byte and must leave the other 126 bytes
in the pipe.

Each invocation uses a disposable directory and 60-second subprocess
deadlines. The reviewer keeps its own admission policy and staging behavior.
The probe source was copied from the [public SEC/EDGAR implementation](https://github.com/black-belt-badger/sec-edgar-api/blob/396cb13/ci/archive-io-count.c).
Its MIT notice is included in [cbits/LICENSE](cbits/LICENSE).
