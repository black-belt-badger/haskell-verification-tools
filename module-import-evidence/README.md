# GHC import evidence

The GHC 9.10.3 plugin `Verification.GHC.ImportEvidence` records imports
after GHC resolves them, including the resolved unit and module name.
Use it in a tools build to collect evidence for `plan-diagrams modules`.
See [the module diagram workflow](../plan-diagrams/README.md) for capture
options and the offline replay.
