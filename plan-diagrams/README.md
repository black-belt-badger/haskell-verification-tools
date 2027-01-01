# Build and runtime diagrams

The `plan-diagrams` executable turns one selected component of a resolved
Cabal plan into `evidence.json` and `dependencies.puml`. It includes
reachable build units, their recorded flags and source kinds, and the
direct edges recorded in `depends` and `exe-depends`. The JSON separately
lists nodes reached only indirectly from the selected root. If a
dependency unit has several possible components for an edge, the graph
shows the unit and the evidence records the ambiguity. Traversal stops
at that unit.

Run after the build has produced its plan, using the exact project root
and the revision represented by the checked-out sources. The configuration
label can use ASCII letters, digits, periods, underscores, hyphens and
plus signs. Use a new directory in a private staging tree.

```sh
stack run plan-diagrams -- dist-newstyle/cache/plan.json . hekate-client lib default "$revision" "$stage/client"
```

A Cabal tools project can call the same executable with
`cabal run plan-diagrams --` and those arguments. Use this invocation in
the caller's build after the applicable plan is ready. Declare separate
roots for libraries, executables and tests. The tool reads Cabal 3.16
plans and does not invoke Cabal or discover component edges from source.
The project owns the revision and configuration labels. The evidence
omits local paths and remote locations and retains available source
digests and Git revisions. The output is deterministic across checkout
paths and plan row order. Compare a freshly generated tree with tracked
output to detect edits or obsolete files.

The dependency, module and sequence views generate PlantUML source
offline. The SVG stage below uses Java 21.
## Generate views as part of a build

Install `plan-diagrams` in a separate tools project or CI job. In the
repository's build entry point, wrap the native build and evidence
collection in one invocation.

```sh
plan-diagrams build . tools/diagrams.json "$revision" "$assets" "$stage/views" -- \
  ./tools/build-and-capture stack
plan-diagrams build . tools/diagrams.json "$revision" "$assets" "$stage/cabal-views" -- \
  ./tools/build-and-capture cabal
```

The wrapper runs the command once from the project root and sets
`PLAN_DIAGRAMS_CAPTURE_DIR` to an empty, private directory. The caller's
script runs its usual Stack or Cabal build, then writes the selected
inputs there before exiting successfully. For example, a Cabal
dependency view can use these commands in the script.

```sh
cabal build lib:hekate-client
cp dist-newstyle/cache/plan.json "$PLAN_DIAGRAMS_CAPTURE_DIR/plan.json"
```

Use the plan path for the actual Cabal build configuration. In a Stack
workflow, a separate Cabal plan describes that companion build. Label
its configuration accordingly. The schema accepts a Cabal plan for
dependency and module views, and module captures must match the plan's
unit and compiler.

The schema-1 recipe selects each view by a unique name. Capture paths
in the recipe are relative to the capture directory. Dependency views
specify `plan`, `package`, `component`, and `configuration`. Module
views add `inventory` and `captures`. Sequence views specify
`transcript` and `run`. See the [complete recipe](../checks/build-diagrams/recipe.json)
and [fixture producer](../checks/build-diagrams/producer.sh).
Use a build-only recipe for structural views. For a test build, collect
each declared sequence during the same invocation, including a skipped
transcript when appropriate.

Use this entry point for clean and incremental builds. It regenerates
every selected view on success. A new bundle contains the relative
index and each view's evidence, PlantUML, SVG and render manifest.
Skipped sequences keep their omission evidence, and an empty recipe
produces an empty index. A failed build, missing declared evidence or
failed render leaves the destination unpublished. Choose a fresh
destination under an existing staging directory.

## Publish the versioned diagram tree

Run the same build and capture command with `--write` to regenerate
`derived/repo/diagrams`. Commit the generated tree alongside its
inputs. Use `--check` in CI to regenerate into a private staging
directory and report changed, missing or unexpected paths.

```sh
plan-diagrams build --write . tools/diagrams.json "$revision" "$assets" -- \
  ./tools/build-and-capture stack
plan-diagrams build --check . tools/diagrams.json "$revision" "$assets" -- \
  ./tools/build-and-capture stack
```

Each invocation runs the native build and stages a complete new bundle.
Write mode replaces the generated directory in a single Linux
filesystem operation after generation succeeds. First-time writes
create the directory. Later writes require the generated notice as an
ownership marker. The complete replacement removes stale views and
files. Keep authored material and other derived outputs outside this
directory. Check mode compares paths, bytes and Git executable bits
without changing the versioned tree.

The versioned index records the recipe digest, generator version and
per-view evidence digests. Render manifests record the renderer, font
and output digests. For frozen evidence from an external checkout, set
`sourceRevision` in the recipe to the full source SHA. The generator
validates it against the captured revision and records it in the index.
For local builds, pass the current checkout SHA for capture validation
and omit `sourceRevision`. Versioned evidence leaves out the enclosing
checkout SHA so the commit that adds the generated files can pass the
next drift check. Give the sequence producer a stable run label and
keep transient logs outside the source tree. Use the same compiler
distribution and locked package inputs when comparing live module views.

The [offline publication fixture](../checks/diagram-publication/README.md)
shows both modes against a checked-in Hekate tree.

## Compose pinned repository views

The project owner commits a schema-1 catalog naming a published
dependency view for each selected library or executable. Stage each
repository's published diagram tree in a directory under the artifact
root. The generator reads the local files and checks the catalog's
SHA-256 pin for each `index.json` and the manifest's digest for the
selected evidence. It does not need sibling checkouts.

```sh
plan-diagrams compose tools/members.json "$artifacts" "$assets" "$stage/project"
plan-diagrams compose --write . tools/members.json "$artifacts" "$assets"
plan-diagrams compose --check . tools/members.json "$artifacts" "$assets"
```

In the [example catalog](../checks/diagram-composition/pins.json), each
member records a unique root name, GitHub repository, source commit,
publication commit, bundle directory, manifest SHA-256 and view name.
The publication commit locates the member view under
`derived/repo/diagrams`. The catalog owner supplies the identity of the
downloaded or copied artifact. If that artifact declares a
`sourceRevision`, it must match the catalog. The tool verifies bytes
offline without contacting the named repositories.

The project view coalesces units with the same package, version,
component, evidenced source and build context, including compiler ABI,
configuration and flags. A checkout and a Git dependency can resolve to
the same source commit. Distinct revisions or configurations keep
separate nodes. Direct relationships retain their contributing views,
with a link from each root to its pinned member detail in `targets.md`
and the machine-readable evidence. The graph uses only the relationships
observed in the selected Cabal views.

Write and check modes own `derived/project/diagrams`. They use the
same staging and drift checks as repository publication, including
removal of obsolete views. The [bounded offline fixture](../checks/diagram-composition/README.md)
uses Hekate libraries with separate CLI and TUI roots.

## Deploy the project overview to GitHub Pages

The project owner's CI should regenerate and check its landed project
tree, then upload `derived/project/diagrams` as an Actions artifact
named `diagram-pages-source`. Upload it from the same push workflow
that checks the tree. Enable GitHub Actions as the Pages publishing
source in the project owner. Use a disposable site for the first
deployment. [GitHub Pages workflow setup](https://docs.github.com/en/pages/getting-started-with-github-pages/using-custom-workflows-with-github-pages)

In the project owner, call the reusable workflow at a full Common
tooling SHA. Use that same SHA for `tools-revision`. Replace `CI` if
the owner's push workflow uses a different name.

```yaml
name: Publish project diagrams
on:
  workflow_run:
    workflows: [CI]
    types: [completed]
jobs:
  pages:
    permissions:
      actions: read
      contents: read
      pages: write
      id-token: write
    uses: black-belt-badger/haskell-verification-tools/.github/workflows/diagram-pages.yml@FULL_COMMON_TOOLING_SHA
    with:
      tools-revision: FULL_COMMON_TOOLING_SHA
```

The reusable workflow accepts a successful push run from the project
owner's default branch. It checks that the run SHA is still the branch
tip and fetches the source artifact from that run. It queries the
repository and Pages visibility, checks the audience of each linked
member, and re-renders the SVG before staging the static site. The
deployer checks the landed SHA and site audience again before release.
The site contains the overview, its evidence and render manifests, and
the pinned member links.

The project owner must use a destination with matching visibility.
Foreign member repositories must be public. A private project's own
views can use a private Pages site with the repository's audience.
When no matching site exists, keep the generated tree in the private
repository. [Private Pages availability](https://docs.github.com/en/pages/getting-started-with-github-pages/changing-the-visibility-of-your-github-pages-site)

The [offline Pages fixture](../checks/diagram-pages/README.md) exercises
packaging and audience boundaries without deploying its private data.

### Include project C4 scenarios on Pages

Run `compose-c4 --check` in the landed push workflow. Upload
`derived/project/c4` as `c4-pages-source` from that same run, alongside
the dependency artifact. Set the reusable workflow input
`include-c4: true` next to `tools-revision`.

The site adds a `/c4/` index with links to the scenario evidence,
verified SVGs and pinned dependency views. The packer checks the
audience of each scenario's build, runtime and linked library
repositories. It verifies the evidence digest and reproduces each
pinned render. Skipped scenarios publish their omission evidence.
The publication manifest records the C4 index and per-scenario digests.
See the [bounded public and private replay](../checks/c4-pages/README.md).

## Compose pinned C4 project scenarios

The project owner's C4 catalog pins library dependency views and pairs
each executable dependency view with its own published `c4-dynamic`
view, run and track. Use the same member fields as dependency
composition. Both scenario inputs must identify the same repository and
source revision. Capture the run against the exact executable build
and put that versioned dependency view's `evidenceSha256` in the
transcript as `buildEvidenceSha256`. The build producer supplies this
identity from the build that the test actually runs.

```sh
plan-diagrams compose-c4 tools/c4-project.json "$artifacts" "$assets" "$stage/c4"
plan-diagrams compose-c4 --write . tools/c4-project.json "$artifacts" "$assets"
plan-diagrams compose-c4 --check . tools/c4-project.json "$artifacts" "$assets"
```

Composition checks both manifests and evidence digests, the run and
track, and the transcript's build digest. It re-renders the pinned
dynamic source and verifies its render manifest digest. Each scenario
keeps its own runtime evidence and SVG. Skipped runs retain their
omission evidence. The index links only exact library build identities
from each executable's resolved dependency graph and reports stale or
ambiguous library matches for the catalogued components.

Versioned composition owns `derived/project/c4`. Its `index.md`
links the per-run artifacts and pinned library views. The project keeps
runtime evidence scoped to each test run. Deployment and system-context
views need their own evidence. The
[bounded Hekate fixture](../checks/c4-project/README.md) shows separate
CLI and TUI runs, including an independently advanced library pin.

From a checkout with the Stack dependencies available, run the
[offline Hekate fixture](../checks/plan-diagrams/README.md).

```sh
./checks/plan-diagrams/replay.sh
```

Append `--pin` from a clean checkout of a published revision to build in
an independent Stack project locked to that full Git SHA. The Git entry
includes `archive-inventory`, `cabal-origin` and `plan-diagrams`. The
tested plan is Linux, Stack 3.11.1 and GHC 9.10.3.

## Capture compiler-resolved imports

Use the separate [GHC 9.10.3 capture plugin](../module-import-evidence/README.md)
on the selected component during a tools build. Make
`module-import-evidence` available to that compiler and supply these GHC
options in order. Use the same compiler, package database, flags, CPP
options and generated modules as the selected build.

```sh
stack exec -- ghc --make -fno-code -package module-import-evidence \
  -fplugin=Verification.GHC.ImportEvidence \
  "-fplugin-opt=Verification.GHC.ImportEvidence:$captures" \
  "-fplugin-opt=Verification.GHC.ImportEvidence:$configuration" \
  "-fplugin-opt=Verification.GHC.ImportEvidence:$revision" \
  "${component_ghc_args[@]}"
```

Create a fresh, empty absolute `$captures` directory for this component.
The plugin forces recompilation so GHC invokes the capture hook even on
an incremental tools build. It records the resolved unit and module for
each direct import, including implicit imports and imports whose names
are unused. Logical source line and column are retained when GHC supplies
them. The driver must wait for successful typechecking before projection.
Discard captures from a failed build.

Supply a UTF-8 inventory of the component's expected implementation
modules, one name per line including generated modules. Derive it from
the selected build so the capture directory can be checked independently.
Boot and signature files do not create implementation
records. The Cabal unit ID must be the one GHC was given for the build.

```sh
plan-diagrams modules "$plan" "$project" hekate-shared lib "$configuration" \
  "$revision" "$inventory" "$captures" "$stage/shared-modules"
```

The command writes `modules.puml` and `evidence.json`. It checks the
inventory, compiler, revision, configuration and unit against the
selected inputs. Each node is keyed by resolved unit and module. An
import into another unit is shown as a dependency without inventing
outgoing edges for it. Each record is capped at 2 MiB and the inventory
at 256 KiB. Keep plugin dependencies in the tools build.

Run [the offline Hekate module fixture](../checks/module-diagrams/README.md)
with `./checks/module-diagrams/replay.sh`. Append `--pin` to replay the
published checkout in a clean Stack project.

## Project an observed sequence

After a scenario finishes, write its redacted observations to a schema-1
JSON transcript. Pass the checkout SHA and run identifier expected by
the caller.

```sh
plan-diagrams sequence "$transcript" "$revision" "$run" "$stage/sequence"
```

The transcript records the revision, run, scenario, binding, protocol,
outcome, producer path, source capture SHA-256, participants and ordered
tracks. See the [Hekate fixture](../checks/sequence-diagrams/display-nov.json)
for the field names and an example. Keep the original capture with the
test run. The tool checks the expected revision and run labels and
carries the source fingerprint into its evidence. The caller owns the
capture and redaction. Transcripts are capped at 2 MiB.

Each event carries a source reference. The view supports requests,
replies, one-way notifications, process starts and exits. A reply
must match a preceding request on the same track with the opposite
endpoints. Unanswered requests are retained and listed as omissions
in the evidence. Multiple tracks render in a PlantUML `par` block.
Each arm preserves observed order within its track and leaves
ordering between tracks unspecified.

The command writes `sequence.puml` and `evidence.json` into a fresh
directory. A skipped scenario or a successful run with zero observations
writes only omission evidence. A failed scenario or an invalid
transcript returns an error. Reproduce the
[bounded Hekate scenarios](../checks/sequence-diagrams/README.md) with
`./checks/sequence-diagrams/replay.sh --local "$assets"`.

## Generate observed C4 views

The build recipe supports two C4 views from a fresh
[observed transcript](#project-an-observed-sequence). Use
`c4-containers` with `transcript` and `run` for one run's
processes and directed observed protocol traffic. Use `c4-dynamic`
with those fields and a `track` for the individual messages in that
track's observed order. Both views use the same build, write and
drift-check commands as the structural and sequence views.

A process is shown when the transcript records its start as the
child of a spawn event or records its exit. A message supplies a
relationship only when both of its endpoints have that process
evidence. The index retains the event and track references. Keep
process IDs distinct within a run. A test double with process
evidence appears within that test's scope.

A `c4-containers` entry with only `kind` and `name` records
`no-runtime-evidence`. Use it for library-only builds. A skipped
test or a dynamic track with no supported interactions also produces
omission evidence. A declared missing, invalid or stale transcript
fails the build.

See the [bounded Hekate fixture](../checks/c4-views/README.md) for a
recipe and both protocol versions.

### Carry requirement references from an observed run

A transcript producer can supply `requirementReferences` explicitly.
Each entry points from a recorded request, reply or notification to
one versioned requirement declaration.

~~~json
{
  "event": "portable/reply",
  "requirement": {
    "id": "HK-PORT-01",
    "repository": "diagram-fixture/requirements",
    "revision": "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee",
    "path": "packages/hekate-shared/src/Hekate/Contract.hs",
    "line": 24
  }
}
~~~

The revision names the owning declaration and may differ from the
observed executable's checkout. The capture must name an actual
interaction event. Repository C4 indexes retain mappings for the
relationships shown in each view. Project composition carries them
through the pinned scenario and Pages applies its repository audience
rules to the requirement source as well. A run with no mapping has
no requirement reference field. These references record which
requirement the observation concerns. The source declaration owns
the obligation, and the observation retains its original scope.

See the [bounded requirements replay](../checks/c4-requirements/README.md)
for a synthetic Hekate example.

## Generate a C4 component view from executable wiring

The `Verification.Diagrams.Wiring` library in `plan-diagrams` supports
typed, in-process pipelines. Wrap a callable group with `component`.
Use `connect` to feed the result of one group into the next. The
executable uses this same wiring to run the actions and capture the
component declarations and connection call sites.

Call `runWiringCaptured` with a fresh capture path under
`PLAN_DIAGRAMS_CAPTURE_DIR`, the full checkout revision, the run ID,
the assembled wiring and its input. It writes the capture after the
actions return. Use `runWiring` for runs that need no capture. The
capture records the executable name and Haskell module coordinates.
It omits inputs, results and filesystem paths.

Add a `c4-components` recipe view with `capture`, `run` and
`executable`. The build verifies those identities against the checkout
and renders one executable boundary, its wired groups and their
directed result handoffs. The supported shape is one linear pipeline
of at most 32 uniquely named groups. An entry with only `kind` and
`name` records `no-explicit-component-wiring`. Use that entry when the
evidence consists of a build target, imports, or process observations
alone. A configured capture must be fresh and valid. The standard
write and drift-check commands handle changes to the diagram or its
removal.

See the [bounded Hekate wiring fixture](../checks/c4-components/README.md).

## Generate a declared Compose deployment view

Use a `c4-compose` build recipe with `capture`, `configuration`,
`profiles` and the ordered repository-relative `files` used for the
resolution. The producer runs Compose for the whole project with those
files and explicit profiles. For example, from the project root:

```sh
docker compose -f compose.yaml -f startup.yaml --profile contract \
  config --format json > "$PLAN_DIAGRAMS_CAPTURE_DIR/model.json"
jq -n --arg rev "$(git rev-parse HEAD)" \
  --slurpfile model "$PLAN_DIAGRAMS_CAPTURE_DIR/model.json" \
  '{schema:1,checkoutRevision:$rev,configuration:"changed",profiles:["contract"],
    files:["compose.yaml","startup.yaml"],model:$model[0]}' \
  > "$PLAN_DIAGRAMS_CAPTURE_DIR/changed.json"
```

Control Compose's environment and file inputs in the producer. Keep the
resolved model and capture files in the private scratch directory. The
recipe validates the capture's checkout, configuration, selected profiles
and ordered files. The generated view includes resolved services, optional
image references, and declared `depends_on` conditions. It records an
omission for an absent optional dependency and rejects a missing required
dependency. An empty deployment emits omission evidence.

The view describes declared startup requirements. Shared networking,
ports and application environment values supply no edges and are omitted
from the output. The renderer uses the bundled C4 deployment macros.
[Compose configuration](https://docs.docker.com/reference/cli/docker/compose/config/) · [Startup order](https://docs.docker.com/compose/how-tos/startup-order/)

See the [bounded Compose fixture](../checks/compose-deployment/README.md)
for the default profile, a profile-enabled test double, and a startup override.

## Generate a declared C4 system context view

Use a `c4-context` view with the same `capture`, `configuration`, `profiles`
and `files` as the Compose deployment view. The resolved Compose project
name identifies the system in that configuration. Explicit
[`external_links` declarations](https://docs.docker.com/reference/compose-file/services/#external_links)
identify named external participants. Each project-to-participant link
preserves the service, alias and source entry of every supporting
declaration. It records declared configuration, with no observed traffic
or inferred people. Internal identities and competing aliases are omitted.

Without a distinct external link the build writes omission evidence and
removes any obsolete context diagram. A view with only `kind` and `name`
records `no-system-boundary`. Use that form for a library or executable
without a machine-consumed boundary. A configured capture must match its
checkout, files and profiles. The normal build, versioned write and
drift-check commands generate the evidence index and, where supported,
PlantUML and offline SVG. This adapter currently consumes Compose captures.

See the [bounded Hekate fixture](../checks/c4-context/README.md).

## Generate a declared Kubernetes deployment view

Use a `c4-kubernetes` build recipe with `capture`, `configuration`,
`defaultNamespace`, and the ordered repository-relative `files` used
to render one environment. The build producer stages rendered resources
as a JSON `v1/List` inside a schema-1 capture. For example, when the
producer has rendered the resources as individual JSON objects:

```sh
jq -s '{apiVersion:"v1",kind:"List",items:.}' rendered/*.json \
  > "$PLAN_DIAGRAMS_CAPTURE_DIR/resources.json"
jq -n --arg rev "$(git rev-parse HEAD)" \
  --slurpfile resources "$PLAN_DIAGRAMS_CAPTURE_DIR/resources.json" \
  '{schema:1,checkoutRevision:$rev,configuration:"laboratory",defaultNamespace:"default",
    files:["deploy/laboratory.json"],resources:$resources[0]}' \
  > "$PLAN_DIAGRAMS_CAPTURE_DIR/kubernetes.json"
```

Resources use their explicit namespace, or the recipe's default when
the renderer left it unset. The view records core Services and Pods,
`apps/v1` Deployment, StatefulSet, DaemonSet and ReplicaSet pod
templates, and `batch/v1` Job and CronJob pod templates. The evidence
retains workload identity, template path, declared replica count where
supplied, and regular, init and native sidecar container declarations.

Each Service link means its entire selector matches the labels of a
Pod or pod template in the same namespace. The view records omissions
for selectorless Services, ExternalName Services and selectors without
a matching target. It records declared routing selection, with no live
endpoint, readiness, or traffic inference. The generator ignores other
resource types and omits the diagram if none are supported.
[Kubernetes Services](https://kubernetes.io/docs/concepts/services-networking/service/)

The [bounded Kubernetes fixture](../checks/kubernetes-deployment/README.md)
exercises same-name resources across namespaces and changes a selector
without changing the workload definitions.

## Generate a planned Terraform deployment view

Use a `c4-terraform` build recipe with `capture`, `configuration` and
the ordered repository-relative `files` used for the plan. From the
repository build producer, export the saved plan and wrap its JSON in a
schema-1 capture.

```sh
terraform show -json "$saved_plan" > "$PLAN_DIAGRAMS_CAPTURE_DIR/plan.json"
jq -n --arg rev "$(git rev-parse HEAD)" \
  --slurpfile plan "$PLAN_DIAGRAMS_CAPTURE_DIR/plan.json" \
  '{schema:1,checkoutRevision:$rev,configuration:"laboratory",
    files:["deploy/main.tf"],plan:$plan[0]}' \
  > "$PLAN_DIAGRAMS_CAPTURE_DIR/terraform.json"
```

The adapter reads complete format-1 plans. It shows planned managed
resources with unindexed root-module addresses and labels their planned
actions. Root configuration expressions produce reference edges only
when the referenced address resolves to a supported resource in that
plan. Explicit `depends_on` declarations produce separate provisioning
edges. Both are plan relationships. Expression evidence labels the
source attribute as known, unknown after apply, or unavailable, using
`after_unknown` and field presence. The diagram summarizes how many
top-level resource attributes are unknown.

The generated tree omits raw plan and state values, nested map keys,
and indexed instance keys. It leaves out members of child modules,
indexed resources, data sources and delete-only changes. Keep the saved
plan and its JSON export in build scratch. The
[bounded Terraform fixture](../checks/terraform-deployment/README.md)
uses Terraform's built-in resource to vary a value from unknown to known
without applying anything. [Terraform JSON plan format](https://developer.hashicorp.com/terraform/internals/json-format)

## Join declared Kubernetes images to build receipts

Use the `c4-image-joins` build recipe with the same `capture`,
`configuration`, `defaultNamespace`, and `files` as the Kubernetes
view. Add an `artifacts` capture path and the expected
`buildConfiguration`. The build producer stages a schema-1
receipt document for the current checkout and build configuration.
For example, after building an image with Buildx `--metadata-file`:

```sh
jq -n --arg rev "$(git rev-parse HEAD)" \
  --slurpfile metadata "$PLAN_DIAGRAMS_CAPTURE_DIR/seller-image.json" \
  '{schema:1,checkoutRevision:$rev,configuration:"hekate-image-build",artifacts:
    [{id:"seller-image",receipt:"seller-image.json",metadata:$metadata[0]}]}' \
  > "$PLAN_DIAGRAMS_CAPTURE_DIR/build-receipts.json"
```

Each receipt uses a unique build artifact ID and capture path. The
adapter compares the SHA-256 digest in the declared image reference
with Buildx's `containerimage.digest` in the requested build scope.
A unique match produces a declared image-to-artifact binding between
the exact namespaced workload container and its build receipt.
Tags, unmatched digests and ambiguous matches produce omission
evidence. The generator does not contact a registry.
[Buildx image metadata](https://docs.docker.com/reference/cli/docker/buildx/build/#metadata-file)

The join view retains source references to both declarations. It leaves
Kubernetes routing and observed runtime interactions in their respective
views. See the [bounded Hekate fixture](../checks/image-joins/README.md)
for same-name workloads, missing pins, and competing receipts.

## Render a view to SVG offline

Prepare the renderer assets once on a networked machine.

```sh
assets=$(mktemp -d)
./checks/diagram-svg/prepare.sh "$assets"
```

The preparation script fetches PlantUML 1.2025.4 and DejaVu 2.37, verifies
the release digests and extracts the four DejaVu Sans faces. Keep the
assets available in the offline environment. Rendering checks the jar and
font bytes again. Use Linux with Fontconfig and Java 21 on PATH.

```sh
plan-diagrams render "$assets" "$stage/client" "$stage/client-svg"
plan-diagrams render "$assets" "$stage/shared-modules" "$stage/shared-modules-svg"
plan-diagrams render "$assets" "$stage/sequence" "$stage/sequence-svg"
```

The renderer accepts the dependency, module, sequence and C4 syntax
generated by this tool. It runs PlantUML in its sandbox with a private
font configuration, using Smetana for graphs and PlantUML's sequence
layout for transcripts. The input grammar excludes
external includes, embedded URLs and caller-supplied rendering directives.
C4 source uses the exact standard-library include bundled in the
digest-pinned PlantUML jar. [C4-PlantUML](https://github.com/plantuml-stdlib/C4-PlantUML)
Each view has a 20-second render deadline. The command creates a new
output directory containing the source, evidence, SVG and `render.json`.
The manifest binds the input and output digests to the jar, font and style
pins. Publish the fresh directory after verification.

Run `./checks/diagram-svg/replay.sh --local "$assets"` for the
[bounded Hekate replay](../checks/diagram-svg/README.md). From a clean
checkout of a published revision use `--pin` to build the four tools
packages in an independent Stack project locked to that Git SHA.
