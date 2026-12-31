# Offline Hekate Terraform deployment fixture

The synthetic configuration names Hekate's buyer, seller and worker
roles and uses the built-in `terraform_data` resource. Terraform
1.17.2 generated the two checked-in plan exports without provider
downloads, a backend, or an apply. The fixture removes the plan timestamp
and sorts the unordered relevant-attribute list.

The buyer references the seller in both plans. Its input is unknown
after apply in the pending plan, and known in the second plan. The
worker's input is known in both. The audit resource also has a
separate explicit provisioning dependency. The fixture has synthetic
sensitive values and a synthetic indexed key to exercise redaction.

The replay checks the change in knowledge status, removal of an
expression edge, deterministic output across reordered inputs, and
refusal of malformed, duplicate, stale and incomplete plans. It runs
from the saved JSON and needs no Terraform executable. To regenerate
the plan exports with the original Terraform version, run
`./checks/terraform-deployment/resolve.sh "$directory"` with an
existing output directory.

With the [renderer assets](../../plan-diagrams/README.md#render-a-view-to-svg-offline)
and Java 21 available, run the replay. Use `--pin` instead of
`--local` from a clean checkout at a published commit to run from an
independent Stack project locked to that full SHA.

```sh
./checks/terraform-deployment/replay.sh --local "$assets" "$output"
```
