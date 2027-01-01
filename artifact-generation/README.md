# artifact-generation

Run a trusted generator in a fresh output directory. Use `check` to
compare the staged files with the destination and `update` to publish
the declared files. Both commands require an exact staged inventory.

Run from the consumer project root. The recipe is JSON. The command
appends the absolute staging directory to the argument vector and runs
it in `workingDirectory`.

~~~json
{
  "schema": 1,
  "workingDirectory": ".",
  "destination": "docs/generated",
  "executable": "stack",
  "arguments": ["exec", "sec-edgar-brick-demo-generate", "--"],
  "outputs": ["filings.tui.yaml", "filings.scxml", "guide.md", "bindings.json"]
}
~~~

~~~sh
stack build
artifact-generation update ci/generation.json
artifact-generation check ci/generation.json
~~~

Ollama uses `ollama-brick-demo-generate` with `chat.tui.yaml` and
`chat.scxml` in the same inventory. Keep each demo's other smoke tests.

Both modes reject a failing generator and missing, extra or non-regular
staged files. Check compares bytes and executable bits for declared
destination paths. It leaves the destination untouched. Update preserves
other files, including reviewed PNGs. The destination's parent directory
must already exist. On Linux, cooperating commands lock that parent and
update exchanges the complete candidate tree atomically. Use a
destination on a filesystem that supports hard links and atomic
directory exchange. Give other checkout writers exclusive access while
they change the destination. The generator is responsible for writing
its output only to the supplied directory.

Build the executable from a tools-only Stack project pinned to a full
commit with the `archive-inventory`, `artifact-generation` and `source-archive` subdirs.
See the [bounded clean Stack replay](../checks/artifact-generation/README.md).

## Check a Stack source distribution

Use the same recipe with the exact archive from `stack sdist`.

~~~sh
artifact-generation check-sdist \
  "$archive" sec-edgar-brick-demo ci/generation.json
~~~

The command uses the bounded Stack source distribution reader, checks
archived members before building, and invokes
the packaged executable from a private extracted project. It uses the
packaged `stack.yaml` and `stack.yaml.lock` and the recipe's
`stack exec EXECUTABLE --` form. The package argument selects the
generator build target. Provision the compiler and pinned dependencies
in advance for offline use. The tool executes packaged Haskell code, so
verify source archives you trust.

The [source archive replay](../checks/artifact-sdist/README.md) covers
missing members, byte drift and build failures.
