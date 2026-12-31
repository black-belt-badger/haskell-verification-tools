# Offline Hekate Kubernetes deployment fixture

The synthetic rendered list uses Hekate's buyer and seller roles in a
laboratory and preview namespace. Both namespaces contain a Service and
a Deployment named `seller`. The unqualified resources use the
laboratory default namespace. The laboratory has a zero-replica canary,
a standalone buyer Pod and a native sidecar in the stable Deployment.
The images and Secret values are fixture data.

The replay checks selector conjunction, namespace isolation and template
labels, including a deliberate difference between a Deployment's
metadata labels and its pod-template labels. It switches the laboratory
Service to the canary, removes the selector, and checks that the preview
relationship survives both changes. It also checks selectorless and
ExternalName Services, manifest ordering, stale or missing captures,
duplicate resource identities, and removal of an obsolete view. No
cluster, kubeconfig or container image is needed.

With the [renderer assets](../../plan-diagrams/README.md#render-a-view-to-svg-offline)
and Java 21 available, run the replay. Use `--pin` instead of
`--local` from a clean checkout at a published commit to run from an
independent Stack project locked to that full SHA.

```sh
./checks/kubernetes-deployment/replay.sh --local "$assets" "$output"
```
