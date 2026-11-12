#!/usr/bin/env bash
# Vault's listener over TLS (D2): installs the server certificate and key from SSM
# (scripts/create-vault-tls.sh) on the Vault host, writes vault.hcl with the TLS listener, restarts
# Vault only if something changed (it unseals itself with KMS), and checks it answers over HTTPS with
# the bootstrap CA. Over SSM; the host reads the key with its own role. amonsul up runs it.
set -Eeuo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=lib/tf.sh
source "$repo_root/scripts/lib/tf.sh"
# shellcheck source=lib/progress.sh
source "$repo_root/scripts/lib/progress.sh"
permanent_dir="$repo_root/terraform/permanent"
region=${AWS_REGION:-${AWS_DEFAULT_REGION:-us-east-1}}
export AWS_PAGER=""

[[ -f $repo_root/terraform/vault/vault-ca.pem ]] || {
  echo "ERROR: terraform/vault/vault-ca.pem is missing: run scripts/create-vault-tls.sh first" >&2
  exit 1
}
vault_instance=$(tf "$permanent_dir" output -json service_instance_ids | jq -r '.vault')
vault_ip=$(tf "$permanent_dir" output -json service_private_ips | jq -r '.vault')
kms_key_id=$(tf "$permanent_dir" output -raw vault_kms_key_id)
project_prefix=$(tf "$permanent_dir" output -raw project_prefix)
ca_b64=$(base64 -w0 "$repo_root/terraform/vault/vault-ca.pem")

remote_script="region='$region'
project_prefix='$project_prefix'
vault_ip='$vault_ip'
kms_key_id='$kms_key_id'
ca_b64='$ca_b64'
$(cat <<'REMOTE'
set -Eeuo pipefail
config=/srv/vault/config
new=$(mktemp -d)
trap 'rm -rf "$new"' EXIT

# The host has no AWS CLI: a pinned aws-cli container reads SSM with the instance role.
read_parameter() {
  docker run --rm --network host \
    amazon/aws-cli:2.34.64@sha256:61beb8d127f3955415f866d647a0d9a3377497069e086af0594a6b1443970b5a \
    ssm get-parameter --region "$region" --name "/$project_prefix/$1" --with-decryption \
    --query Parameter.Value --output text
}
read_parameter vault/tls-cert > "$new/vault.crt"
(umask 077; read_parameter vault/tls-key > "$new/vault.key")
printf '%s' "$ca_b64" | base64 --decode > "$new/ca.pem"
grep -q 'BEGIN CERTIFICATE' "$new/vault.crt" && grep -q 'PRIVATE KEY' "$new/vault.key"

cat > "$new/vault.hcl" <<VAULT_CONFIG
ui = true
disable_mlock = true
api_addr = "https://$vault_ip:8200"
cluster_addr = "https://$vault_ip:8201"

storage "raft" {
  path    = "/vault/data"
  node_id = "vault-0"
}

listener "tcp" {
  address         = "0.0.0.0:8200"
  tls_cert_file   = "/vault/config/tls/vault.crt"
  tls_key_file    = "/vault/config/tls/vault.key"
  tls_min_version = "tls12"
}

seal "awskms" {
  region     = "$region"
  kms_key_id = "$kms_key_id"
}
VAULT_CONFIG

install -d -m 0750 -o 100 -g 100 "$config/tls"
changed=false
for file in tls/vault.crt tls/vault.key tls/ca.pem vault.hcl; do
  source_file="$new/$(basename "$file")"
  if ! cmp -s "$source_file" "$config/$file"; then
    mode=0640; [[ $file == tls/vault.key ]] && mode=0600
    install -m "$mode" -o 100 -g 100 "$source_file" "$config/$file"
    changed=true
  fi
done
if [[ $changed == true ]]; then
  docker restart vault >/dev/null
  echo 'PASS: Vault configuration changed; Vault restarted'
fi

# 200 active, 429 standby: unsealed and serving over TLS with the bootstrap CA's certificate.
code=000
for _ in $(seq 1 60); do
  code=$(curl -sS -o /dev/null -w '%{http_code}' --cacert "$config/tls/ca.pem" \
    https://127.0.0.1:8200/v1/sys/health 2>/dev/null || true)
  [[ $code == 200 || $code == 429 ]] && break
  sleep 2
done
[[ $code == 200 || $code == 429 ]] || { echo "ERROR: Vault did not answer over TLS (HTTP $code)" >&2; docker logs --tail 30 vault >&2; exit 1; }
echo "PASS: Vault serves TLS and is unsealed (HTTP $code)"
REMOTE
)"

encoded_script=$(printf '%s' "$remote_script" | base64 -w0)
remote_command="printf '%s' '$encoded_script' | base64 --decode | sudo /bin/bash"
parameters=$(jq -nc --arg command "$remote_command" '{commands:[$command]}')
command_id=$(aws ssm send-command --region "$region" --instance-ids "$vault_instance" \
  --document-name AWS-RunShellScript --parameters "$parameters" --query 'Command.CommandId' --output text)
status=Pending
for attempt in $(seq 1 90); do
  status=$(aws ssm get-command-invocation --region "$region" --command-id "$command_id" \
    --instance-id "$vault_instance" --query 'Status' --output text 2>/dev/null || echo Pending)
  case $status in Pending|InProgress|Delayed) ;; *) break ;; esac
  (( attempt % 10 == 0 )) && progress_note "Vault: SSM command $status"
  sleep 3
done
output=$(aws ssm get-command-invocation --region "$region" --command-id "$command_id" \
  --instance-id "$vault_instance" --query '[StandardOutputContent,StandardErrorContent]' --output json)
jq -r '.[0]' <<<"$output"
[[ "$status" == Success ]] || { jq -r '.[1]' <<<"$output" >&2; exit 1; }
