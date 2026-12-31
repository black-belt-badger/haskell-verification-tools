# Offline C4 Pages publication replay

The public site packages the [pinned Hekate fixture](../c4-project/README.md)
as separate CLI and TUI scenarios alongside the dependency overview.
The private cases use a synthetic application and a foreign private
library to verify the audience checks. The replay also tests a skipped
run, edited SVG refusal, deterministic staging, and exclusion of extra
files. The optional CI artifact contains the public fixture site.

With the [renderer assets](../../plan-diagrams/README.md#render-a-view-to-svg-offline)
and Java 21 available, run the replay. Use `--pin` instead of `--local`
from a clean checkout at a published commit for an independent Stack
project locked to that full SHA.

```sh
./checks/c4-pages/replay.sh --local "$assets" "$output"
```
