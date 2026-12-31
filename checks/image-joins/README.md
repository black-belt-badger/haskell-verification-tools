# Offline Hekate image evidence joins

This replay extends the [bounded Kubernetes fixture](../kubernetes-deployment/README.md)
with synthetic image digests and Buildx receipts. The laboratory seller
has one matching image artifact. The preview seller has the same short
workload name and two receipts for its distinct digest. A canary has
an artifact with the expected name and a different image digest.
Tag-only containers receive no binding.

The replay checks that only a unique digest match links a workload
container to a build receipt. An extra receipt makes the existing
match ambiguous and the generated view disappears without affecting
declared Kubernetes routing. It also checks stale, malformed, missing
and duplicate receipts and verifies that unselected Buildx metadata
stays out of the generated tree. The fixture needs no cluster, registry,
or image build.

With the [renderer assets](../../plan-diagrams/README.md#render-a-view-to-svg-offline)
and Java 21 available, run the replay. Use `--pin` instead of
`--local` from a clean checkout at a published commit to run from an
independent Stack project locked to that full SHA.

```sh
./checks/image-joins/replay.sh --local "$assets" "$output"
```
