#!/usr/bin/env bash
# GitLab project access tokens for Jenkins, created or rotated straight into SSM. No token is ever
# printed, passed as a command argument or written to disk.
#
#   scripts/gitlab-project-tokens.sh create   both tokens; refuses if a parameter already exists
#   scripts/gitlab-project-tokens.sh rotate   new values for both (GitLab rotate API), SSM overwritten
#   scripts/gitlab-project-tokens.sh status   names, scopes and expiry of the project's tokens
#
# Asks once for a GitLab token with the api scope (your personal token; it is only held in memory).
# Needs the platform up (gitlab.<domain> through the edge). After create or rotate, run
# scripts/configure-jenkins-runtime.sh so Jenkins picks up the new values.
set -Eeuo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=lib/tf.sh
source "$repo_root/scripts/lib/tf.sh"
permanent_dir="$repo_root/terraform/permanent"
region=${AWS_REGION:-${AWS_DEFAULT_REGION:-us-east-1}}
action=${1:-}
project_path=${GITLAB_PROJECT:-mark.etlis/weather-app-deploy}
# GitLab allows at most a year; rotation is due before that (C9: renewal).
valid_days=${GITLAB_TOKEN_DAYS:-330}
export AWS_PAGER=""

case $action in create|rotate|status) ;; *) sed -n '2,10p' "$0" >&2; exit 2 ;; esac
for command_name in aws curl jq terraform; do
  command -v "$command_name" >/dev/null || { echo "ERROR: $command_name is required" >&2; exit 1; }
done

prefix=$(tf "$permanent_dir" output -raw project_prefix)
domain=$(tf "$permanent_dir" output -raw domain_name)
api="https://gitlab.$domain/api/v4/projects/$(jq -rn --arg p "$project_path" '$p|@uri')"

# name  parameter  access_level (20 Reporter, 40 Maintainer)  scope
tokens=(
  "jenkins-checkout /$prefix/jenkins/gitlab-checkout-token 20 read_repository"
  "jenkins-gitops-push /$prefix/jenkins/gitlab-push-token 40 write_repository"
)

read -rs -p "GitLab token with the api scope: " admin_token
echo
[[ -n $admin_token ]] || { echo "ERROR: no token given" >&2; exit 1; }

# The token goes to curl as a header file on a pipe, never as an argument.
gitlab() {
  local method=$1 path=$2 body=${3:-}
  curl -fsS -X "$method" -H @<(printf 'PRIVATE-TOKEN: %s\n' "$admin_token") \
    -H 'Content-Type: application/json' ${body:+--data "$body"} "$api$path"
}

# Writes the "token" field of a GitLab response on stdin to an SSM SecureString. The token reaches
# the AWS CLI on its stdin as --value: AWS CLI v2 reads a pipe there, but not as --cli-input-json.
# The description carries the expiry; amonsul up warns 30 days before it.
# Usage: store PARAMETER overwrite|no-overwrite TOKEN_NAME
store() {
  local parameter=$1 overwrite=$2 name=$3
  jq -je '.token | strings' |
    aws ssm put-parameter --region "$region" --name "$parameter" --type SecureString "--$overwrite" \
      --description "GitLab project token $name, expires $expires" --value file:///dev/stdin >/dev/null
}

parameter_exists() {
  [[ -n $(aws ssm describe-parameters --region "$region" \
    --parameter-filters "Key=Name,Values=$1" --query 'Parameters[0].Name' --output text | grep -v None) ]]
}

active_token_id() {
  gitlab GET "/access_tokens?state=active&per_page=100" |
    jq -r --arg name "$1" '[.[] | select(.name == $name and .revoked == false)] | first | .id // empty'
}

expires=$(date -u -d "+$valid_days days" +%F)
case $action in
  status)
    gitlab GET "/access_tokens?per_page=100" |
      jq -r '.[] | "\(.name)\tlevel \(.access_level)\t\(.scopes | join(","))\texpires \(.expires_at)\tactive \(.active)"'
    ;;
  create)
    for entry in "${tokens[@]}"; do
      read -r _ parameter _ _ <<<"$entry"
      if parameter_exists "$parameter"; then
        echo "ERROR: $parameter already exists; use rotate" >&2
        exit 1
      fi
    done
    for entry in "${tokens[@]}"; do
      read -r name parameter level scope <<<"$entry"
      id=$(active_token_id "$name")
      if [[ -n $id ]]; then
        # Left by a run that could not store it (its parameter does not exist): its value is gone
        # for good, so rotate it, which also revokes the lost value.
        gitlab POST "/access_tokens/$id/rotate" "$(jq -nc --arg expires "$expires" '{expires_at: $expires}')" |
          store "$parameter" no-overwrite "$name"
        echo "Rotated the existing $name, whose value was never stored, into $parameter (expires $expires)"
        continue
      fi
      body=$(jq -nc --arg name "$name" --arg scope "$scope" --argjson level "$level" --arg expires "$expires" \
        '{name: $name, scopes: [$scope], access_level: $level, expires_at: $expires}')
      gitlab POST /access_tokens "$body" | store "$parameter" no-overwrite "$name"
      echo "Created $name ($scope, access level $level, expires $expires) in $parameter"
    done
    ;;
  rotate)
    for entry in "${tokens[@]}"; do
      read -r name parameter _ _ <<<"$entry"
      id=$(active_token_id "$name")
      [[ -n $id ]] || { echo "ERROR: no active token $name; use create" >&2; exit 1; }
      gitlab POST "/access_tokens/$id/rotate" "$(jq -nc --arg expires "$expires" '{expires_at: $expires}')" |
        store "$parameter" overwrite "$name"
      echo "Rotated $name (expires $expires) into $parameter"
    done
    ;;
esac
unset admin_token
[[ $action == status ]] || echo "Next: scripts/configure-jenkins-runtime.sh (expects checkout read 200, checkout write not 200, push write 200)."
