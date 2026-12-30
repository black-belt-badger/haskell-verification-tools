#!/usr/bin/env bash
set -euo pipefail
work=$1
cd "$repo"
stack=(stack --system-ghc --no-install-ghc --lock-file error-on-write)
timeout -k 5s 240s "${stack[@]}" -j2 test quint-tlc interactive-process cabal-origin archive-inventory --rerun-tests > "$work/tests.log" 2>&1 || { tail -30 "$work/tests.log"; exit 1; }
grep -E 'passed|PASS|Completed' "$work/tests.log"
for cap in 1 4; do
  for suite in interactive-tests process-tests; do
    exe=$(find interactive-process/.stack-work quint-tlc/.stack-work -type f -executable -name "$suite" -print -quit)
    timeout -k 3s 45s "$exe" +RTS -N"$cap" -RTS > "$work/$suite-$cap.log" 2>&1
    echo "$suite -N$cap passed"
  done
done
# Compile in disposable copies with the snapshot package database.
run() {
  local dir=$1 script=$2 result=$3
  echo "$dir/$script"
  timeout -k 3s 85s "${stack[@]}" exec -- bash -ec 'cd "$1"; bash "$2"' review "$work/$dir" "$script" > "$work/$dir/$result" 2>&1 ||
    { tail -25 "$work/$dir/$result"; exit 1; }
}
run A run.sh output.log
run A buffered.sh buffered.log
run A public.sh public.log
run B probe.sh rerun
run B origin.sh origin-results
run B cleanup.sh cleanup-results
run A challenge.sh challenge.log
run B challenge.sh challenge.log
run controls stage.sh stage.log
if [[ -n ${REVIEW_ASSETS:-} ]]; then
  timeout -k 5s 240s "${stack[@]}" exec -- bash -ec 'cd "$1"; bash cached.sh' review "$work/controls" > "$work/controls/cached.log" 2>&1 || { tail -20 "$work/controls/cached.log"; exit 1; }
  cat "$work/controls/cached.log"
fi
timeout -k 5s 210s bash "$work/installed.sh" "$work" > "$work/installed.log" 2>&1 || { tail -20 "$work/installed.log"; exit 1; }
cd "$work"
# These checks confirm the historical observations at this pin. They
# deliberately expect broken outcomes and are not post-fix acceptance tests.
grep -F 'at ECHILD' A/output.log
grep -F '"Z"' A/output.log
grep -F 'Just (Exited ExitSuccess)' A/output.log
grep -F 'ORIGINAL' A/buffered.log
grep -F 'traceJSON = Just ""' A/public.log
grep -F 'accepted True' A/challenge.log
grep -F 'checkout directory mismatch' B/origin-results
grep -F 'timed out after 1s' B/challenge.log
grep -F 'permission denied' B/challenge.log
grep -F 'False,[True,True],True,Left user error (ORIGINAL)' B/challenge.log
grep -F 'True,[False,False],True,Left user error (ORIGINAL)' B/challenge.log
test "$(grep -c 'still in proc",False' B/challenge.log)" = 2
grep -F 'residual workspaces 3' B/rerun
grep -E 'exit=[01]|PASS' installed.log
echo "Pinned observations reproduced"
