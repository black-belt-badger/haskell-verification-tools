# Haddock bundles

Will readers be able to follow the links after you publish? Give
`check-markdown` one extracted source distribution to check local links.
For a release with two related packages, `pack` prepares Haddock API
documentation archives and `check` verifies links between them. The
release owner specifies which pages, assets and routes must be present.

For example, a guide linking to a packaged file passes and prints a
summary. Remove that target and the check exits with code 1, identifying
the page and broken link. The [example tests](../checks/haddock/markdown.sh)
fetch pinned sources during setup. The checks run offline and skip
external websites.

Use Linux with Stack 3.11.1, GHC 9.10.3 and `cmark-gfm` on PATH.

## Check one extracted source distribution

Run the public command once per package, with only its packaged files
under `ROOT`. This example starts in a clean tools checkout.

```sh
stack --system-ghc --no-install-ghc --lock-file error-on-write run haddock-bundles -- \
  check-markdown /path/to/hekate-shared-0.1.0.0
```

The caller validates and extracts the archive into a private, stable
directory. Its canonical path is the boundary. All entries underneath
must be regular files or directories. The command rejects symlinks,
including directory loops, and special files before reading documents.
Keep the tree unchanged during verification. No policy, generated index,
sibling checkout or network connection is needed by the installed command.

* Scan every UTF-8 `.md` file recursively (case-insensitive extension).
  Require at least one page. Render with `cmark-gfm`, including tables,
  reference links, images and inline HTML. Code samples are never run.
* Resolve relative links against the containing page. Ignore queries,
  split off the fragment and decode UTF-8 percent escapes once. An empty
  path refers to the current page. Check existing files and directories.
  Reject absolute local paths (including `///path`), `file:` URIs and
  traversal above the root. Skip other schemes and URLs with a nonempty
  authority such as `//example.org`. Surrounding whitespace in HTML URLs
  is ignored. Use `%20` for a leading or trailing space in a filename.
* Match fragments exactly. Markdown heading IDs use lowercased rendered
  text, keeping letters, numbers, underscores, hyphens and spaces. Spaces
  become hyphens. Repeated IDs take the first free suffix (`-1`, `-2`, …).
  Setext headings and inline emphasis work. Fenced comments are not headings.
  HTML IDs and named anchors are recognized in Markdown and `.html`/`.htm`.
  SVG fragments follow the bundle rules for IDs, views and media fragments.
  Reject fragments on directories and other file types. Only Markdown
  pages are scanned for outgoing links.
* Exit 0 prints a summary. Exit 1 reports a failure on stderr. A broken
  link identifies its source page and rendered URL. The caller retains
  policy for required pages, routes, examples and quickstarts.

### External Stack use

Use a tools-only `stack.yaml` and pin the full tested Git revision. Use
a PR head for testing and the landed SHA after green push CI for adoption.

```yaml
snapshot: lts-24.67
compiler: ghc-9.10.3
packages: []
extra-deps:
  - git: https://github.com/black-belt-badger/haskell-verification-tools.git
    commit: <full-40-character-tools-commit>
    subdirs: [haddock-bundles]
```

```sh
stack --system-ghc --no-install-ghc build haddock-bundles
tool="$(stack --system-ghc --no-install-ghc path --snapshot-install-root)/bin/haddock-bundles"
"$tool" check-markdown "$ROOT"
```

The executable is a Git dependency in this project. Read it directly from
the snapshot so the same command works when Stack reuses a cached build.
Commit the generated Stack lock and use `--lock-file error-on-write` for
subsequent builds. `unix` is a direct dependency for file type checks.
The locked repository dependency list is unchanged.

### Replay standalone Markdown checks

Run [`./checks/haddock/markdown.sh`](../checks/haddock/markdown.sh) from
the repository root to build the executable from its Cabal sdist in an
isolated Stack project. Optionally pass an installed executable as its
only argument. Setup requires Bash, Git, GNU coreutils, tar, cabal-install
3.16.1.0 and public network access. The replay builds four sdists from
[pinned Hekate sources](https://github.com/black-belt-badger/hekate/tree/41a6c83c393d2194fe6e1a9fba427a4803ba7dca).
It checks each extraction independently under `C` and `C.utf8` with only
`cmark-gfm` on PATH. It removes an actual linked file, injects broken
references, images, fragments and sibling links, and exercises duplicate
headings, Unicode, path containment, and missing renderer diagnostics.

## Check published documentation links

`check-published` checks links from the HTML a reader receives at a
public entry page. Supply a trusted JSON policy with four fields.

| Field | What to supply |
| --- | --- |
| `entry` | Starting HTTPS URL, optionally with a section fragment. |
| `entryFinal` | Exact URL expected after redirects, including any section fragment. |
| `allowed` | Exact request URLs without fragments. Include entry and link URLs and any permitted redirect hops. |
| `links` | Objects with the exact rendered `href` and expected `final` URL. Use a release or commit-specific final URL to check revision. |

When a site renders a different DOM identifier, supply `anchorId`
alongside the fragment in `final`. The [Ollama policy](../checks/haddock/published/ollama-policy.json)
uses GitHub's `user-content-` anchor prefix. Entry and section checks
require UTF-8 HTML with real IDs or named anchors. The check uses the
first HTML base URL and resolves each redirect. The final URL check
establishes the route and revision encoded in that URL. Use an immutable
destination when the revision matters.

```sh
haddock-bundles check-published policy.json --offline responses.json
haddock-bundles check-published policy.json --live
```

In offline mode, map request URLs to objects with `status`, optional
`contentType`, `location` and `body`. The
[SEC/EDGAR responses](../checks/haddock/published/sec-responses.json)
show minimal responses for the published README failures. Live mode
makes anonymous HTTPS GETs without cookies, proxies or automatic
redirects. Use an allowlist of public destinations you trust. Both modes
allow up to 24 links, 32 fetch attempts, five redirects per route, 2 MiB
per response and 30 seconds total. Live mode sets a five-second response
timeout. It expects uncompressed responses and only checks links named in
the policy.

Run the bounded offline cases with
`./checks/haddock/published/replay.sh`. Pass `--pin` from a clean
checkout of a published commit to run them using an independently locked
Stack project. CI uses the offline responses.

## Check exposed module coverage before packing

Use the selected release's Cabal descriptor and its resolved build
configuration to check the package's `publicModules` policy.

```sh
haddock-bundles --policy ci/haddock/policy.json check-coverage \
  sec-edgar-api.cabal lib r0 x86_64-linux ghc-9.10.3
```

Use `lib` for the main library or `lib:NAME` for a public sublibrary.
Pass the package revision or Git pin as the revision label. The caller
supplies the descriptor for that revision and every resolved Cabal flag
with repeated `--flag NAME=true` or `--flag NAME=false`. The command
resolves descriptor conditionals offline with the supplied target and
compiler. A private or unbuildable component is refused. Reexported
module names count toward coverage.

Use `--exclude MODULE` for each intentional omission from documentation.
The command reports missing and unexpected policy entries together.
An optional `--generated DIRECTORY` also checks the generated source page
for each included, locally exposed module. The paired archive checks
below still handle rendered links, assets and private documentation.

To reproduce the published SEC/EDGAR omission and the Ollama control,
prepare the exact release fixtures once, then run the bounded check.

```sh
fixtures=$(mktemp -d)
./checks/haddock/coverage/prepare.sh "$fixtures"
./checks/haddock/coverage/replay.sh "$fixtures"
```

Preparation downloads digest-checked release archives and the pinned
corrected policy. The assertions use local inputs. They also cover an
unexpected declaration, a missing source page, the SEC/EDGAR private
library and a conditional module controlled by a build flag.
From a clean checkout of a published tools commit, append `--pin` to
the replay command to build and use the exact Git dependency in an
independent Stack project. The toolchain is Stack 3.11.1 and GHC 9.10.3.

## Pack and check paired Haddock archives

The bundle commands read Cabal-produced gzip source and Haddock tarballs
containing regular files and directories under the package-version directory. The
packer writes normalized USTAR gzip bundles. The checker reads UTF-8 Markdown,
HTML, CSS, SVG and the Haddock JSON index. SVG document types are refused.

Supply the release owner's trusted JSON policy. It lists package names,
public module pages, private Source repairs, required assets, expected
paired links and base method link repairs. Release versions are taken from
the two archive names and the base version is supplied to `pack`. The
[SEC/EDGAR fixture policy](../checks/haddock/sec-edgar.json) documents the
shape and provides a working example.

```sh
stack --lock-file error-on-write run haddock-bundles -- --policy "$policy" \
  pack "$source_tarball" "$raw_haddock_tarball" "$output_tarball"
stack --lock-file error-on-write run haddock-bundles -- --policy "$policy" \
  check "$api_docs_tarball" "$client_docs_tarball" --regression
```

For the Client, also pass `--private-source` with the generated private
library Source HTML page. `--base-version` defaults to 4.20.2.0. The packer
follows referenced source assets and checks portable paths before publishing
the archive. The offline checker validates local targets and fragments,
paired package routes, required Source and Contents links, search entries,
and machine paths, including encoded paths.

## Replay the release pair

Run `./checks/haddock/replay.sh` with Cabal 3.16.1.0 and both the C and
C.utf8 locales. It fetches the pinned public MIT-licensed SEC/EDGAR source
trees, builds the two source distributions and Haddock bundles, and runs the
checker in both locales. Building fixtures can fetch dependencies. Packaging
and link checking use the local files only. The regression checks remove
one target or anchor at a time and inject an encoded machine path. They
also round-trip transitive CSS, responsive images, objects, SVG references
and literal and escaped UTF-8 files.

Use a full, tested public Git commit in a tools-only Stack plan. Keep the
policy with the downstream release verifier. From either extracted source
distribution, point the same installed command at the local source and
Haddock inputs and supply both packed documentation archives to `check`.
