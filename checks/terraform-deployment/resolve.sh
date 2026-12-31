#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'
unset TF_CLI_ARGS TF_CLI_ARGS_init TF_CLI_ARGS_plan TF_CLI_ARGS_show TF_DATA_DIR TF_WORKSPACE TF_LOG TF_LOG_PATH
here=$(cd -P -- "$(dirname "$0")" && pwd)
output=$(realpath -e -- "$1")
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
cp "$here/fixture/main.tf" .
# No providers are downloaded: terraform_data is built into Terraform.
export TF_IN_AUTOMATION=1 CHECKPOINT_DISABLE=1 TF_CLI_CONFIG_FILE=/dev/null
timeout 30s terraform init -input=false -backend=false -no-color > /dev/null
for fixture in pending known; do
  defer=false
  if [[ $fixture == pending ]]; then defer=true; fi
  timeout 30s terraform plan -input=false -refresh=false -no-color \
    -var="defer_seller_value=$defer" -out="$fixture.tfplan" > /dev/null
  timeout 15s terraform show -json "$fixture.tfplan" |
    jq -S 'del(.timestamp) | if .relevant_attributes then .relevant_attributes |= sort_by(.resource,.attribute) else . end' \
      > "$output/$fixture.json"
done
