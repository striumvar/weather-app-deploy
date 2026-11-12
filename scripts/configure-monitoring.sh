#!/usr/bin/env bash
set -Eeuo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=lib/tf.sh
source "$repo_root/scripts/lib/tf.sh"
permanent_dir="$repo_root/terraform/permanent"
region=${AWS_REGION:-${AWS_DEFAULT_REGION:-us-east-1}}

monitoring_instance=$(tf "$permanent_dir" output -json service_instance_ids | jq -r '.monitoring')
project_prefix=$(tf "$permanent_dir" output -raw project_prefix)
# Facts for the configs (compose reads .env; Mimir and Loki expand them): from the outputs.
infra_env=$(tf "$permanent_dir" output -json monitoring_buckets | jq -r '"MIMIR_BUCKET=\(.mimir)\nLOKI_BUCKET=\(.loki)"'
  printf 'AWS_REGION=%s\nDOMAIN=%s\n' "$region" "$(tf "$permanent_dir" output -raw domain_name)")

# The whole monitoring/ folder, packed and encoded so it fits inside one SSM command.
bundle=$(tar -C "$repo_root/monitoring" -cz . | base64 -w0)

# Runs as root on the monitoring host. Quoted heredoc: nothing below is expanded here,
# only the three variable lines (bundle, region, project_prefix) above it.
remote_script="bundle='$bundle'
region='$region'
project_prefix='$project_prefix'
infra_env='$infra_env'
$(cat <<'REMOTE'
set -Eeuo pipefail

config_dir=/srv/monitoring/config
password_file=/srv/monitoring/grafana-admin-password

# Replace the config folder with exactly what is in the repo.
staging=$(mktemp -d)
printf '%s' "$bundle" | base64 --decode | tar -xz -C "$staging"
rm -rf "$config_dir"
mv "$staging" "$config_dir"
printf '%s\n' "$infra_env" > "$config_dir/.env"
chown -R root:root "$config_dir"
chmod 0755 "$config_dir"
find "$config_dir" -type f -exec chmod 0644 {} +

# Data folders, owned by the user each container runs as (see compose.yaml).
install -d -m 0750 -o 10001 -g 10001 /srv/monitoring/data/mimir /srv/monitoring/data/loki
install -d -m 0750 -o 472 -g 472 /srv/monitoring/data/grafana

# Grafana runs as 472 and reads its admin password from this file.
if [[ ! -s "$password_file" ]]; then
  (umask 077; openssl rand -base64 32 > "$password_file")
fi
chown 472:472 "$password_file"
chmod 0400 "$password_file"

# Alerting secrets from SSM, read with the instance role. The host has no AWS CLI, so a pinned
# aws-cli container reads them (host network: same metadata access as the host itself).
read_parameter() {
  docker run --rm --network host amazon/aws-cli:2.34.64@sha256:61beb8d127f3955415f866d647a0d9a3377497069e086af0594a6b1443970b5a ssm get-parameter --region "$region" \
    --name "/$project_prefix/$1" --with-decryption --query 'Parameter.Value' --output text
}
smtp_password=$(read_parameter monitoring/smtp-password)
slack_token=$(read_parameter slack/bot-token)
[[ -n "$smtp_password" && -n "$slack_token" ]]
# Gmail shows app passwords in groups of four; the spaces are not part of the password.
(umask 077; printf '%s' "${smtp_password// /}" > /srv/monitoring/smtp-password)
(umask 077; printf 'SLACK_BOT_TOKEN=%s\n' "$slack_token" > /srv/monitoring/grafana-secrets.env)
unset smtp_password slack_token
chown 472:472 /srv/monitoring/smtp-password
chmod 0400 /srv/monitoring/smtp-password /srv/monitoring/grafana-secrets.env
echo 'PASS: alerting secrets written'

cd "$config_dir"
docker compose pull --quiet
docker compose up --detach --remove-orphans --force-recreate
echo 'PASS: monitoring stack started'

wait_ready() {
  local name=$1 url=$2
  for _ in $(seq 1 60); do
    if curl -fsS -o /dev/null "$url"; then
      echo "PASS: $name ready"
      return 0
    fi
    sleep 5
  done
  echo "ERROR: $name not ready after 5 minutes; last log lines:" >&2
  docker logs --tail 30 "$name" >&2
  return 1
}

wait_ready mimir http://127.0.0.1:9009/ready
wait_ready loki http://127.0.0.1:3100/ready
wait_ready grafana http://127.0.0.1:3000/api/health
REMOTE
)"

# Send it over SSM (same pattern as configure-jenkins-runtime.sh) and wait for the result.
encoded_script=$(printf '%s' "$remote_script" | base64 -w0)
remote_command="printf '%s' '$encoded_script' | base64 --decode | sudo /bin/bash"
parameters=$(jq -nc --arg command "$remote_command" '{commands:[$command]}')
command_id=$(aws ssm send-command --region "$region" --instance-ids "$monitoring_instance" \
  --document-name AWS-RunShellScript --parameters "$parameters" \
  --query 'Command.CommandId' --output text)

status=Pending
for _ in $(seq 1 240); do
  status=$(aws ssm get-command-invocation --region "$region" --command-id "$command_id" \
    --instance-id "$monitoring_instance" --query 'Status' --output text 2>/dev/null || echo Pending)
  case $status in Pending|InProgress|Delayed) sleep 5 ;; *) break ;; esac
done
# The PASS lines always; the remote stderr (readiness retries) only if the step failed.
output=$(aws ssm get-command-invocation --region "$region" --command-id "$command_id" \
  --instance-id "$monitoring_instance" --query '[StandardOutputContent,StandardErrorContent]' --output json)
jq -r '.[0]' <<<"$output"
[[ "$status" == Success ]] || {
  jq -r '.[1]' <<<"$output" >&2
  exit 1
}