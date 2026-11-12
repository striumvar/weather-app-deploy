#!/usr/bin/env bash
# GitLab project settings that used to exist only in the GitLab UI, applied from here:
#   scripts/configure-gitlab.sh          apply (idempotent)
#   scripts/configure-gitlab.sh --check  report differences, change nothing (exit 1 if any)
# - default branch production; "delete source branch" off by default
# - production protected: push and merge Maintainers, no force push
# - webhooks for the two Jenkins jobs: push events on production only, the secret from SSM
#   (/<prefix>/jenkins/gitlab-webhook-secret, created here once if it does not exist)
# - no deploy keys (reported, never deleted)
# Asks once for a GitLab token with the api scope (held in memory only). Needs the platform up.
set -Eeuo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=lib/tf.sh
source "$repo_root/scripts/lib/tf.sh"
permanent_dir="$repo_root/terraform/permanent"
region=${AWS_REGION:-${AWS_DEFAULT_REGION:-us-east-1}}
mode=${1:-apply}
project_path=${GITLAB_PROJECT:-mark.etlis/weather-app-deploy}
export AWS_PAGER=""
[[ $mode == apply || $mode == --check ]] || { sed -n '2,11p' "$0" >&2; exit 2; }
for command_name in aws curl jq openssl terraform; do
  command -v "$command_name" >/dev/null || { echo "ERROR: $command_name is required" >&2; exit 1; }
done

prefix=$(tf "$permanent_dir" output -raw project_prefix)
domain=$(tf "$permanent_dir" output -raw domain_name)
api="https://gitlab.$domain/api/v4/projects/$(jq -rn --arg p "$project_path" '$p|@uri')"
secret_parameter="/$prefix/jenkins/gitlab-webhook-secret"
hook_urls=(
  "https://jenkins.$domain/project/weather-app-pipeline"
  "https://jenkins.$domain/project/infrastructure/terraform-pipeline"
)
drift=0

read -rs -p "GitLab token with the api scope: " admin_token
echo
[[ -n $admin_token ]] || { echo "ERROR: no token given" >&2; exit 1; }

# Token as a header file and request bodies on stdin: neither shows up in a process list.
gitlab() {
  local method=$1 path=$2
  curl -fsS -X "$method" -H @<(printf 'PRIVATE-TOKEN: %s\n' "$admin_token") \
    -H 'Content-Type: application/json' --data-binary @- "$api$path"
}
report() { echo "DRIFT: $*"; drift=1; }

# Project settings.
project=$(gitlab GET "" </dev/null)
[[ $(jq -r .default_branch <<<"$project") == production ]] || report "default branch is $(jq -r .default_branch <<<"$project")"
[[ $(jq -r .remove_source_branch_after_merge <<<"$project") == false ]] || report "delete source branch is on by default"
if [[ $drift == 1 && $mode == apply ]]; then
  jq -nc '{default_branch: "production", remove_source_branch_after_merge: false}' | gitlab PUT "" >/dev/null
  echo "Set default branch production, delete source branch off"
fi

# Protection of production.
protection=$(gitlab GET /protected_branches/production </dev/null 2>/dev/null || true)
if [[ -z $protection ]]; then
  report "production is not protected"
  [[ $mode == --check ]] || {
    jq -nc '{name: "production", push_access_level: 40, merge_access_level: 40, allow_force_push: false}' |
      gitlab POST /protected_branches >/dev/null
    echo "Protected production (push and merge: Maintainers, no force push)"
  }
else
  levels=$(jq -c '[.push_access_levels[].access_level, .merge_access_levels[].access_level] | unique' <<<"$protection")
  [[ $levels == "[40]" ]] || report "production push/merge access levels are $levels (expected Maintainers only); change them in GitLab"
  if [[ $(jq -r .allow_force_push <<<"$protection") != false ]]; then
    report "force push to production is allowed"
    [[ $mode == --check ]] || { jq -nc '{allow_force_push: false}' | gitlab PATCH /protected_branches/production >/dev/null; echo "Force push to production disabled"; }
  fi
fi

# Webhook secret: created once, never replaced (Jenkins reads it at every bring-up).
if [[ $(aws ssm describe-parameters --region "$region" --parameter-filters "Key=Name,Values=$secret_parameter" \
      --query 'length(Parameters)' --output text) != 1 ]]; then
  report "$secret_parameter does not exist"
  [[ $mode == --check ]] || {
    # On the AWS CLI's stdin as --value; AWS CLI v2 cannot read --cli-input-json from a pipe.
    openssl rand -hex 32 | tr -d '\n' |
      aws ssm put-parameter --region "$region" --name "$secret_parameter" --type SecureString --no-overwrite \
        --value file:///dev/stdin >/dev/null
    echo "Created $secret_parameter"
  }
fi

# Webhooks. GitLab never returns the secret, so apply always rewrites it from SSM.
hooks=$(gitlab GET "/hooks?per_page=100" </dev/null)
for url in "${hook_urls[@]}"; do
  hook=$(jq -c --arg url "$url" '[.[] | select(.url == $url)] | first // empty' <<<"$hooks")
  if [[ -z $hook ]]; then
    report "no webhook for $url"
  else
    wanted='.push_events == true and .push_events_branch_filter == "production" and .merge_requests_events == false
      and .tag_push_events == false and .enable_ssl_verification == true'
    [[ $(jq -r "$wanted" <<<"$hook") == true ]] || report "webhook $url has other settings"
  fi
  [[ $mode == --check ]] && continue
  secret=$(aws ssm get-parameter --region "$region" --name "$secret_parameter" --with-decryption \
    --query Parameter.Value --output text)
  body=$(WEBHOOK_SECRET=$secret jq -nc --arg url "$url" '{url: $url, token: env.WEBHOOK_SECRET, push_events: true,
    push_events_branch_filter: "production", merge_requests_events: false, tag_push_events: false,
    note_events: false, issues_events: false, pipeline_events: false, job_events: false,
    enable_ssl_verification: true}')
  if [[ -z $hook ]]; then
    gitlab POST /hooks <<<"$body" >/dev/null
    echo "Created webhook $url"
  else
    gitlab PUT "/hooks/$(jq -r .id <<<"$hook")" <<<"$body" >/dev/null
    echo "Updated webhook $url (settings and secret)"
  fi
  unset secret body
done
extra=$(jq -r --argjson urls "$(printf '%s\n' "${hook_urls[@]}" | jq -R . | jq -sc .)" \
  '.[] | select(.url as $u | $urls | index($u) | not) | .url' <<<"$hooks")
[[ -z $extra ]] || report "other webhooks exist (left alone): $extra"

keys=$(gitlab GET /deploy_keys </dev/null | jq -r '.[].title')
[[ -z $keys ]] || report "deploy keys exist (left alone): $keys"

unset admin_token
if [[ $mode == --check ]]; then
  [[ $drift == 0 ]] && echo "GitLab settings match." || exit 1
else
  echo "GitLab settings applied."
fi
