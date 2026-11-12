#!/usr/bin/env bash
# Creates one SSM SecureString from a value typed at the prompt (never echoed, never an argument):
#   scripts/put-ssm-secret.sh slack/bot-token          -> /<prefix>/slack/bot-token
#   scripts/put-ssm-secret.sh monitoring/smtp-password
# Refuses an existing parameter; replacing one is a deliberate aws ssm put-parameter --overwrite.
set -Eeuo pipefail
repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=lib/tf.sh
source "$repo_root/scripts/lib/tf.sh"
region=${AWS_REGION:-${AWS_DEFAULT_REGION:-us-east-1}}
export AWS_PAGER=""
name=${1:?usage: $0 NAME (below /<project prefix>/)}
prefix=$(tf "$repo_root/terraform/permanent" output -raw project_prefix)
parameter="/$prefix/${name#/}"
read -rs -p "Value for $parameter: " SECRET_VALUE
echo
[[ -n $SECRET_VALUE ]] || { echo "ERROR: empty value" >&2; exit 1; }
# The value reaches the AWS CLI on its stdin as --value (printf is a shell builtin, so no process
# carries it); AWS CLI v2 cannot read --cli-input-json from a pipe.
printf '%s' "$SECRET_VALUE" |
  aws ssm put-parameter --region "$region" --name "$parameter" --type SecureString --no-overwrite \
    --value file:///dev/stdin >/dev/null
unset SECRET_VALUE
echo "Created $parameter"
