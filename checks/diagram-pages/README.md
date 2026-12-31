# Offline Pages publication replay

The public fixture uses the bounded Hekate composition with separate
CLI and TUI roots. The private fixture assigns the synthetic TUI root to
a separate private application. The replay verifies byte-stable public
packaging, exclusion of extra files, rejection of a public destination
for the private application, acceptance for its own private site, and
rejection of the same bundle for a different private audience. It also
checks an edited SVG against a fresh offline render. The optional
artifact contains only the public fixture site.

With the [renderer assets](../../plan-diagrams/README.md#render-a-view-to-svg-offline)
prepared and Java 21 on PATH, run the replay. Use `--pin` instead of
`--local` from a clean checkout at a published commit to run from an
external Stack project locked to that full Git SHA.

```sh
./checks/diagram-pages/replay.sh --local "$assets" "$output"
```

The [Pages guide](../../plan-diagrams/README.md#deploy-the-project-overview-to-github-pages)
describes the live workflow. Its receipt uses the project owner's live
GitHub repository and Pages metadata. The bounded replay supplies local
receipts and performs no deployment.
