# Bounded artifact generation replay

The SEC/EDGAR and Ollama fixtures use their real four-path inventories
with a small synthetic Haskell generator. It accepts a staged output
directory, an argument containing spaces and a fixture working
directory. Both cases check stale and missing destination files, a
fifth output, a missing staged output, and a generator that fails
after writing three files. The replay compares destination bytes,
preserves a reviewed PNG and verifies repeatable updates.

Run `checks/artifact-generation/replay.sh --local OUTPUT_DIR` with the
repository's pinned Stack and system GHC. From a landed checkout, use
`--pin` for a clean external Stack project. That setup fetches the
pinned tools and reuses the configured Stack stores. The fixture
itself needs no network.
