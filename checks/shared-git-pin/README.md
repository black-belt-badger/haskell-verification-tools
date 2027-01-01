# Bounded Stack and npm Git pin replay

The SEC/EDGAR and Ollama fixtures use their real Stack extra-dependency
and npm lock layouts. The replay covers aligned pins, a consistently old
npm manifest and lock, a stale Stack lock, a different repository using
the same commit, a missing or ambiguous lock entry, and an npm tag.
It also verifies that the check leaves the input files intact.

Use `checks/shared-git-pin/replay.sh --local OUTPUT_DIR` or `--pin`
from the landed checkout to use a clean external Stack consumer. The
fixture reads only its generated local files. The external setup fetches
the exact tooling Git pin.
