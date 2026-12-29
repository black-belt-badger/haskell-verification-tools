# Haskell verification tools

This repository is the public home for Haskell verification tools shared by
Black Belt Badger projects. Consumer repositories keep their own models,
fixtures and assertions about expected results. Shared tools belong here when
multiple projects need the same verification machinery.

## Packages

[arkalos-quint](arkalos-quint/README.md) compiles Quint models and runs TLC
checks. It was moved from Arkalos revision
`356958c34b7ed3a9fb938da327cd275a0cf49302`. The library, package manifests
and process tests are identical to the package published with Ollama API.

Run `stack --lock-file error-on-write test` from this checkout to build the
library and exercise process diagnostics, timeouts and descendant cleanup.
