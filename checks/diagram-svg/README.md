# Offline Hekate SVG replay

Use Linux with Fontconfig, Java 21, plus the Stack/GHC toolchain from the
[plan](../plan-diagrams/README.md) and [module](../module-diagrams/README.md)
fixtures. Separate networked preparation from the offline replay.

```sh
assets=$(mktemp -d)
./checks/diagram-svg/prepare.sh "$assets"
timeout -k 5s 280s ./checks/diagram-svg/replay.sh --local "$assets"
```

From a published clean checkout, use `--pin` for the independent Stack
project. Stack may fetch packages while preparing the build. The fixture
executables and renderer then use local inputs.

The replay renders the client dependency view, tests with Warp, and the
default, CPP and renamed module views. It verifies the manifest and
stable SVG bytes across different paths, locales and time zones.
An include directive, changed jar and failed renderer must leave no
output directory. CI uses the same pinned setup and retains five views
with the JSON and PlantUML inputs.
