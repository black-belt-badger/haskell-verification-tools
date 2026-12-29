# Haddock bundles

Use Linux with Stack 3.11.1, GHC 9.10.3 and `cmark-gfm`. The command
reads Cabal-produced gzip source and Haddock tarballs containing regular
files and directories under the declared package-version directory. It
writes normalized USTAR gzip bundles. The checker reads UTF-8 Markdown,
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
