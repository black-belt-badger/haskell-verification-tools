# Exception-safety review · 30 December 2026

[Issue #27](https://github.com/black-belt-badger/haskell-verification-tools/issues/27) tracks the assessment of [dea68e3498f0f2405e4b8c3ea9df9f820fd17691](https://github.com/black-belt-badger/haskell-verification-tools/tree/dea68e3498f0f2405e4b8c3ea9df9f820fd17691). This directory contains review evidence only. No library, default build or CI change is part of the assessment.

## Independent reports

Both reviewers read the [same 49 files](retained). This includes the three helpers named in #27, the archive digest dependency, all their examples, test suites, package definitions, the Stack lock and CI. They searched the other 25 tracked files for additional callers. Tools outside those call paths were excluded. The SHA-256 of the sorted path list is `2ff0af584427f01f81524c9cb89d17fa5a16893d9636e5af555452ff249a0e92`.

| First pass | After both reports were complete | SHA-256 of original before exchange |
| --- | --- | --- |
| [A · ownership and cancellation](A/report.md) | [A challenges B](A/challenge.md) | `76ce233b78a3ae21301a949dedd28f7e6722c35b6a764f1e9fb87ec7a68ba239` |
| [B · error precedence and false success](B/report.md) | [B challenges A](B/challenge.md) | `fdb9b909d3ac07b1908ae84be41829a8ce7b58a4509860845d0ca9acb32b86e4` |

Both original checksums were verified after the exchange. Published copies omit machine-specific paths. The launch scripts use Stack's package database in place of each reviewer's absolute paths. The reports describe the first passes. The later offline replay and controls below are separate.

## Reproduce

From the checkout containing this directory, run the following as a non-root user on Linux x86-64. The scripts use an ordinary Git archive of the reviewed commit. They require a local clone containing that object, user and network namespaces, procfs, pidfd support, Bash, GNU tools, iproute2, util-linux, jq, GCC, GHC 9.10.3, Stack 3.11.1, cabal-install 3.16.1.0, a populated LTS 24.67 cache and a Cabal index covering 2026-12-23T20:56:35Z.

```sh
./reviews/27/replay.sh
```

For the additional [real Beacon control](controls/Cached.hs), use Java 21 and point to a populated tool cache. This is the command used for the final replay.

```sh
REVIEW_ASSETS="$HOME/.cache/quint-tlc" ./reviews/27/replay.sh
```

[replay.sh](replay.sh) exports the pinned tree, isolates networking to loopback and drops namespace capabilities. [suite.sh](suite.sh) runs with a 600-second limit. It prints a new private scratch directory containing the logs, binaries and deliberately retained cleanup failures. The individual probe scripts run **only from disposable copies** under the driver. Historical assertions require the original failures at this pin. Future fix tests should require the corrected outcomes.

## Reconciliation

| Input and bound | Expected and observed |
| --- | --- |
| Locked Stack suites, 240 s. Interactive and Quint repeated with `-N1` and `-N4`, 45 s each | All passed. This includes 640 incomplete plan prefixes, a cancelled read before EOF, 240 archive permutations, ordinary descendant cleanup and broken-pipe exception precedence. |
| [A signal probe](A/Probe.hs), 11 s. [B paired challenge](B/Discriminate.hs), 17 s | The healthy one-second timeout retained MARKER. Denying the probe's own group stop replaced the timeout and cancellation with EPERM. A second interruption left a zombie which the probe explicitly reaped. The observer saw ECHILD at ordinary-exit signal time. Only the ordering was demonstrated. |
| [Buffered close](A/Buffered.hs), 11 s, and paired 6.5 s children in B | A healthy stop closed both handles by the 500 ms observation. Under denied signals an unbuffered close let the reaping budget expire around 5 s. Ten pending bytes delayed the original exception until about 6.5 s. Both peers exited. This isolates a library-owned flush before the separate reaping budget. |
| [Public wrappers](A/Public.hs), 5 s. [A paired challenge](A/Challenge.hs), 7 s. [B file controls](B/Probe.hs), 15 s | Valid output passed. A read-only archive directory left a jar after success and cancellation. The callback also ran with a jar and no generated module. A missing log or unreadable result lost known child context. A directory looked absent and a writerless FIFO produced empty trace bytes. No observed FIFO hang. Duplicated errors with the empty list first passed. Reversing them failed. A malformed second error hid the first explanation. |
| [Partial acquisition](controls/stage.sh), 9 s plus a 2.2 s marker check | Both compiler sessions wrote into private staging. One local curl stub exited 43 while its peer waited. Exit and diagnostic survived. No descendant marker, workspace, staged file or published partial asset remained. |
| [Real cached tools](controls/cached.sh), 55 s per process | The pinned Quint 0.35.1 and Apalache 0.62.4 passed the healthy typecheck and exit-12 witness control. Removing write permission on the disposable temporary parent during a callback left a workspace despite success. When the callback failed, its exception survived and the workspace remained. This supports a medium severity for cleanup failures. |
| [Fresh Cabal installation](installed.sh), 210 s total, 10 s per verifier | The local probe built in a private store. Missing, truncated, ambiguous and conflicting plans failed. Missing, short, repeated, inconsistent and unreadable library receipts failed. Both restored controls succeeded. [Checkout stat](B/Origin.hs) failed closed but lost the OS error. |

The [reconciliation transcript](observations.txt) contains the final run with scratch paths shortened. Published first-pass logs omit build banners, call stacks and absolute machine paths. The full [previous push CI](https://github.com/black-belt-badger/haskell-verification-tools/actions/runs/52676850071) and [independent consumer](https://github.com/black-belt-badger/haskell-verification-tools/actions/runs/52676850071/job/163021132255) are prior evidence. This review used local stubs for malformed compiler outputs and link-time fault injection confined to probe binaries. It did not induce group ID reuse, send signals to unrelated processes, simulate permanent kernel stalls or rerun online adopter builds. No actual pinned compiler was seen producing contradictory JSON. Synthetic checkout stat failure lost context without validating an incorrect origin. There is no demonstrated incomplete plan or receipt success. A cancellation at an arbitrary byte inside a regular-file receipt read, startup allocation failures and live permission changes outside controlled fixtures remain untested.

The [downstream Counter](https://github.com/black-belt-badger/black-belt-badger/issues/29), [joint release consumer](https://github.com/black-belt-badger/black-belt-badger/issues/30) and [companion review](https://github.com/black-belt-badger/black-belt-badger/issues/32) remain with BBB. Shared verification fixes are tracked individually from #27. No downstream adoption or retirement was performed.

## Follow-up issues

Start with [signal ordering](https://github.com/black-belt-badger/haskell-verification-tools/issues/35), [bounded reaping](https://github.com/black-belt-badger/haskell-verification-tools/issues/36) and [failure precedence](https://github.com/black-belt-badger/haskell-verification-tools/issues/37). Coordinate these changes in the shared Quint process runner. The other findings have separate ownership and controls.

| Owner | Findings |
| --- | --- |
| Interactive processes | [Buffered close before reaping](https://github.com/black-belt-badger/haskell-verification-tools/issues/38) |
| Quint session | [Workspace cleanup](https://github.com/black-belt-badger/haskell-verification-tools/issues/39), [missing compiler artifacts](https://github.com/black-belt-badger/haskell-verification-tools/issues/40) |
| Quint typechecker | [Contradictory JSON keys](https://github.com/black-belt-badger/haskell-verification-tools/issues/41), [lost diagnostics](https://github.com/black-belt-badger/haskell-verification-tools/issues/42) |
| TLC evidence | [Invalid or unreadable traces](https://github.com/black-belt-badger/haskell-verification-tools/issues/43) |
| Cabal origin | [Lost checkout lookup cause](https://github.com/black-belt-badger/haskell-verification-tools/issues/44) |
