# Source archive review

`Verification.Archive.Source` checks gzip/TAR source archives against an
independent checkout inventory or a reference archive. It stages the
validated bytes without interpreting the archive again.

| Policy | Compressed | Expanded | File size | Headers | Regular files | Executables |
| --- | ---: | ---: | ---: | ---: | ---: | --- |
| `SecEdgar` | 33 MiB | 32 MiB | 16 MiB | 256 | Within header limit | Refused |
| `Ollama` | 8 MiB | 32 MiB | 16 MiB | 256 | 128 | Owner-executable flag retained |

```haskell
import Verification.Archive.Source

review :: Policy -> FilePath -> FilePath -> [FilePath] -> FilePath -> FilePath -> IO [FilePath]
review policy checkout top manifest candidate destination = do
  archive <- againstSource policy checkout top manifest candidate
  stageArchive destination archive
```

Supply checkout-relative manifest paths, the archive package root and a
new destination inside a private, quiescent parent. Existing destinations
are refused. A failed stage removes the directory it created before
propagating the exception. Publish or use the staged tree after success.
The library raises IO errors and propagates cancellation. Bound the total
elapsed time at the caller boundary, especially for FIFOs. Build callers
with the threaded runtime.

For a release with a recorded digest, use `copyArchive policy` into a
new file in private scratch space. It publishes only a completed bounded
copy. Verify the digest independently before using `againstReference`.
Reference comparison preserves the original verdicts for member types
and contents. The Ollama stage normalizes permission bits to 0644 or 0755
based on the owner's execute bit. SEC/EDGAR stages with the process umask.
Checkout and reference comparisons check bytes and do not compare source
mode bits. Keep that independent assertion when the caller requires it.

The code derives from the MIT-licensed reviewers pinned by the
[family comparison](../checks/families/prepare.sh). The default tested
plan is Linux with Stack 3.11.1, LTS 24.67 and GHC 9.10.3. See the
[comparison and replay](../checks/families/README.md) for the other
compiler plans owned by each family and for the bounded tests.

From a clean checkout of a published revision run

```sh
./checks/families/shared/replay.sh --pin
```

This creates a separate Stack project with a locked Git dependency and
runs the same fixtures once per policy. Network access may be needed to
prepare the build. The fixture executables use local inputs.
