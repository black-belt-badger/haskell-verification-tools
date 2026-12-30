# Haskell verification tools

This repository is the public home for Haskell verification tools shared by
Black Belt Badger projects. Consumer repositories keep their own models,
fixtures and assertions about expected results. Shared tools belong here when
multiple projects need the same verification machinery.

## Packages

[rollout-summary](rollout-summary/README.md) reports progress across public
GitHub issues. It compares direct children with linked issues and checks
push CI on the commits that closed them. It produces Markdown or JSON.

[quint-tlc](quint-tlc/README.md) returns [typechecked Quint JSON](quint-tlc/README.md#standalone-typechecking)
without Java, Node or TLC. It also compiles Quint models and runs TLC checks.
The [independent Stack consumer](quint-tlc/README.md#independent-stack-consumer)
tests the public Git pin with two concurrent model checks, cold and warm.

Run `stack --lock-file error-on-write test` from this checkout to build the
library and exercise process diagnostics, timeouts and descendant cleanup.

[interactive-process](interactive-process/README.md) runs Linux verification
children with separate binary pipes, a deadline and process group cleanup.

[archive-read-check](archive-read-check/README.md) verifies the byte budget
of the SEC/EDGAR source archive review commands.

[archive-inventory](archive-inventory/README.md) compares decoded members
with expected paths, SHA-256 digests and optional executable flags. The
caller supplies a bounded reader and retains its extraction policy.

[cabal-origin](cabal-origin/README.md) reads Cabal plans, traces component
dependencies and verifies package origins, store receipts and installed
files against independent expectations.

[python-guard](python-guard/README.md) compares Python commands and files in
the Git index and release archives with a consumer-owned baseline and its
target-branch version. Run `stack --lock-file error-on-write test python-guard`
to exercise the scanner and the Git and archive regression tests.

[haddock-bundles](haddock-bundles/README.md) packages Haddock output,
checks paired documentation archives and verifies [standalone Markdown
links](haddock-bundles/README.md#check-one-extracted-source-distribution)
offline.
