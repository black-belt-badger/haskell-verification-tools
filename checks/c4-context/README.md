# Bounded Hekate C4 system context replay

This synthetic fixture uses the buyer, seller and test-double roles from
the [Compose deployment fixture](../compose-deployment/README.md).
The buyer and seller declare links to one external relay. Their startup
requirements, local port, environment values and the library recipe
supply no additional system context elements. The replay verifies source
references, byte-stable regeneration, omission of internal and ambiguous
targets, removal of stale SVG and PlantUML, and rejection of invalid input.

The saved model was resolved without starting any containers. To refresh
it, run from the tooling repository with a clean Compose environment.

~~~sh
docker compose --env-file /dev/null \
  -f checks/compose-deployment/fixture/compose.yaml \
  -f checks/c4-context/external.yaml --profile contract \
  config --format json > checks/c4-context/resolved.json
~~~

Run `checks/c4-context/replay.sh --local ASSET_DIR OUTPUT_DIR` after
preparing the pinned [renderer assets](../diagram-svg/README.md). Use
`--pin` from the landed checkout to replay in a clean external Stack
project. The case itself uses the saved model offline.
