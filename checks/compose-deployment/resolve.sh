#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'
unset COMPOSE_FILE COMPOSE_ENV_FILES COMPOSE_PROFILES COMPOSE_PROJECT_NAME
here=$(cd -P -- "$(dirname "$0")" && pwd)
cd "$here/fixture"
out=$1
compose=(docker compose --env-file /dev/null -f compose.yaml)
timeout 20s "${compose[@]}" config --format json > "$out/default.json"
timeout 20s "${compose[@]}" --profile contract config --format json > "$out/contract.json"
timeout 20s "${compose[@]}" -f startup.yaml --profile contract config --format json > "$out/changed.json"
