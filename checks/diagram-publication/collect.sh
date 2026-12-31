#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'
here=$(cd -P -- "$(dirname "$0")" && pwd)
cp "$here/../plan-diagrams/default.json" "$PLAN_DIAGRAMS_CAPTURE_DIR/plan.json"
cp "$here/../sequence-diagrams/"display-{nov,jul}.json "$PLAN_DIAGRAMS_CAPTURE_DIR/"
if [[ $1 == skipped ]]; then
  jq '.outcome = "skipped" | .tracks = []' "$PLAN_DIAGRAMS_CAPTURE_DIR/display-nov.json" > "$PLAN_DIAGRAMS_CAPTURE_DIR/skipped.json"
  mv "$PLAN_DIAGRAMS_CAPTURE_DIR/"{skipped,display-nov}.json
fi
