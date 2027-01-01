# Interactive verification processes

Use `Verification.Process.Interactive` to test a program that needs input
while it writes output and diagnostics. Pass the child command, a deadline
and a function that drives its three binary streams. The caller decides
what each response and exit code mean.

In the [example](#use-from-stack), the verifier reads a greeting before
sending the final input. A responsive child returns its status and captured
output. If a read stalls until the deadline, the runner raises `ChildTimeout`.
This requires a threaded Linux executable. The [tests](test/Main.hs) run
local children offline after the build. The separate replay downloads
pinned programs.

For compiler invocations with no input and one combined log, see the
[Quint runner][quint-process-hs].

## Run from a clean checkout

Use Stack 3.11.1, GHC 9.10.3 and cabal-install 3.16.1.0. The Linux runner
needs `pidfd_open` (kernel and Linux headers 5.3 or later). It opens the
descriptor through the syscall, so the build also works with Ubuntu 22.04's
glibc. Tests inspect `/proc`. The replay also needs
Bash, Git, GNU sed, tar, gzip and public network access to build the pinned fixtures.

```sh
stack --system-ghc --no-install-ghc --lock-file error-on-write test interactive-process
./checks/interactive-process/replay.sh
```

The local tests run a real child and use pipe events for synchronization.
They check simultaneous 2 MiB binary writes on each output while feeding
2 MiB into stdin, a reader paused after one byte, a preclosed reader,
exact final diagnostics on exit 17, early stdin rejection on exit 42 and
automatic EOF. They also check
launch failure, stalled reads, writes and exit, and a buffered close that
fails both with and without a prior exception. On cancellation, timeout
and normal exit they check that the leader was reaped and the grandchild
is gone or dead awaiting init. Timeout and cancellation must let a callback
finalizer drain stderr to EOF. The normal-exit grandchild inherits the
pipes, so waiting for EOF before terminating it would hang.

The [full-pipe regression](https://github.com/black-belt-badger/haskell-verification-tools/issues/38) uses two self-expiring 6.5-second
peers. A test-only linker wrapper denies group stops for those two peers.
Both pipes are full, and one handle also has ten buffered bytes. In each
case stdout and stderr must be closed at 500 ms, the caller must receive
the original callback exception while the peer is still alive, and the
child must eventually be reaped with all three handles closed.

The [replay][interactive-process-replay-sh] builds a separate
[caller][interactive-process-main-hs] against the Cabal source
distribution and exports both programs at exact commits. The caller uses
`aeson` to parse complete Hekate replies. A negative control prefixes the
first reply with a diagnostic and requires rejection. No Python runs.

| Pinned input | Observed result and scope |
| --- | --- |
| [Hekate CancelHost](https://github.com/black-belt-badger/hekate/blob/b45c749f5b9c18e4f03d74bfe86180056cdfd41f/packaging/consumer/cancel_metadata.py) | Eight cases passed across November and July profiles, `-N1` and `-N4`. Wait for `waiting` on stderr and a listing reply on stdout before release. Cancelling the active ID yields zero effects. A different ID permits one effect and the active reply. Hekate owns the complete metadata matrix and protocol checks. |
| [SEC/EDGAR terminal smoke](https://github.com/black-belt-badger/sec-edgar-demo/blob/e16362cafa19152b49a1c23ca4ab2306513f94f1/ci/terminal_smoke.py) | Five redirected cases passed. Help and the exact two-filing summary exit successfully with clean stderr. Invalid CIK and missing or blank user agent exit 1 with diagnostics and empty stdout. The caller supplies a minimal environment. No live SEC requests run. The PTY, key sequences and screen assertions stay in the demo. |

Both need separate streams, input closure, a deadline, exit status and
cleanup. Only Hekate needs protocol frames and a readiness barrier in the
pipe replay. Read markers with ordinary handle operations under the same
deadline. The helper has no knowledge of either protocol.

## Use from Stack

Add `interactive-process` to the verification component and link its
executable with `-threaded`. Use a full PR head SHA for testing only.
For adoption use the full merged commit after its push CI passes, generate
the consumer's Stack lock, commit it and rerun with `--lock-file error-on-write`.

```yaml
extra-deps:
  - git: https://github.com/black-belt-badger/haskell-verification-tools.git
    commit: <full-40-character-tools-commit>
    subdirs: [interactive-process]
```

```haskell
import qualified Data.ByteString.Char8 as B
import System.Process (proc)
import Verification.Process.Interactive

checkPeer executable = withChild 5000000 (proc executable []) $ \p -> do
  marker <- B.hGetLine (childError p)
  if marker == B.pack "ready"
    then communicate p (B.pack "finish\n")
    else fail ("unexpected marker " ++ show marker)
```

* `withChild` preserves the command, arguments, working directory and
  environment. It sets up a new process group, disables session creation
  and Ctrl-C delegation, closes unrelated descriptors and replaces all
  three stream settings with binary pipes. Use `proc` with ordinary
  credentials. The caller owns any handles in the original specification.
* The positive microsecond budget starts after launch and covers the
  interaction, input closure and leader exit. An expected nonzero status
  is an ordinary `ExitCode`. Expiry throws `ChildTimeout`. Launch errors
  remain `IOException`s. A callback failure or cancellation takes precedence
  over cleanup errors. Otherwise cleanup errors propagate.
* Keep the callback interruptible and all pipe users scoped to it. Stdin
  starts unbuffered. Drain both outputs concurrently when either could
  fill before a marker. `communicate` writes the last input, closes stdin
  and strictly collects the remaining stdout and stderr concurrently.
  If the peer closes stdin early, `communicate` tolerates a broken pipe
  so the caller still receives final diagnostics and status. Check the
  reply for acknowledgement or write directly when delivery errors matter.
  Capture assumes output fits in memory. Use streaming reads for larger data.
  Do not return lazy reads or leave worker threads using the handles.
* A Linux process descriptor observes leader exit without reaping, so
  the group ID remains reserved while inherited writers are terminated.
  On exit, failure or cancellation the helper sends SIGKILL to the group,
  starts the reaper and closes both output handles. If the interaction
  failed, a separate worker closes stdin so a blocked flush cannot delay
  these steps. The caller waits up to five seconds total for the input
  close and reap. If the stop fails, a live peer can keep the input pipe
  open. The workers continue after the deadline while the verifier runs.
  On timeout or cancellation the group is signalled before joining the
  callback. Keep callback finalizers bounded, since they must finish too.
  Use trusted fixtures that stay in the group. Detached processes, external
  reapers, blocked kernel launch and uninterruptible callbacks are outside
  this guarantee.

Library dependencies are `base`, `async`, `bytestring`, `process` and `unix`.
Tests also use `directory`. Compared with `fea52dc`, locked Stack
`ls dependencies` grew from 108 to 109 entries, solely this local package.
The two application builds are isolated replay costs. Neither application
nor Quint is a dependency of the helper.

## Coordinate an independent peer and a contracts child

The [synthetic supervisor](../checks/peer-coordination/fixture/Main.hs)
opens the peer scope first and waits for its readiness marker. It opens
the contracts scope only after the peer requests a command. The supervisor
passes the exact result back to the peer and waits for its acknowledgement.
Setup refusal leaves contracts unlaunched. In the cancellation and timeout
cases, both child leaders are reaped and all six pipes close.

The example uses deliberately small line-based control messages. Keep the
consumer's wire observations and verdicts in the independent peer. A
consumer with larger outputs needs concurrent draining throughout the
interaction. The example uses no socket, TLS service, network or QEMU
guest. Trading Client's Ubuntu 22.04 compiler setup is covered by the
hosted replay. Its Debian guest kernel and packaged transport acceptance
remain downstream checks. [Trading Client peer audit](https://github.com/black-belt-badger/alpaca-trading-client/blob/aa3e05c10e84aad0b91d454289487d5b5fca9671/test/PEER-AUDIT.md)

Run `checks/peer-coordination/replay.sh --local` for the offline
fixture or `--pin` from a landed checkout for a clean external Stack
consumer.

[quint-process-hs]: https://github.com/black-belt-badger/haskell-verification-tools/blob/856ea69e0a13e25df4986a1c2e8003d98433879d/quint-tlc/src/Verification/Quint/Process.hs
[interactive-process-replay-sh]: https://github.com/black-belt-badger/haskell-verification-tools/blob/856ea69e0a13e25df4986a1c2e8003d98433879d/checks/interactive-process/replay.sh
[interactive-process-main-hs]: https://github.com/black-belt-badger/haskell-verification-tools/blob/856ea69e0a13e25df4986a1c2e8003d98433879d/checks/interactive-process/Main.hs
