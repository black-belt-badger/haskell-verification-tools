# Offline Hekate Compose deployment fixture

This synthetic Compose project uses the buyer and seller roles from
the Hekate integration fixture, with an unrelated service and a
profile-gated test double. The offline image names are test values.
The fixture describes a deployment configuration.

The three checked-in JSON files are resolutions of the fixture YAML
from Docker Compose v5.8.1. The default resolution omits the test
double. The contract profile enables it. The startup override changes
the buyer's required seller condition from `service_healthy` to
`service_started`. The optional test double has a separate
`service_completed_successfully` condition.

The replay uses the checked-in JSON with no Docker daemon and no image
pulls. It checks declared facts, scope and known omissions, drift and
stale-view removal, and omission of the synthetic environment and
network data. Use the same Docker Compose version and run
`./checks/compose-deployment/resolve.sh "$output"` to reproduce the
resolved JSON in an existing directory.

With the [renderer assets](../../plan-diagrams/README.md#render-a-view-to-svg-offline)
and Java 21 available, run the replay. Use `--pin` instead of
`--local` from a clean checkout at a published commit to run from an
independent Stack project locked to that full SHA.

```sh
./checks/compose-deployment/replay.sh --local "$assets" "$output"
```
