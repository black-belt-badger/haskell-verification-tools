# Bounded Stack source archive replay

Build a Stack source distribution for each synthetic demo, using its
actual four-output inventory. The verifier builds the packaged Haskell
generator offline with the provisioned toolchain. Three edited fixture
archives test a missing manifest, a guide that differs from generation,
and broken packaged Haskell source. The missing manifest fails before
the first build.

Run `checks/artifact-generation/replay.sh --local OUTPUT_DIR --sdist` or use `--pin`
from the landed checkout to use a clean external Stack consumer. The
external setup fetches the full tooling Git pin. The fixture packages
use only GHC boot libraries.
