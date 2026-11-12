#!/usr/bin/env bash
# TLS for Vault's own listener (D2). Vault cannot issue its own first certificate, so a small bootstrap
# CA outside AWS signs it:
#   scripts/create-vault-tls.sh          create the CA if needed, issue a server certificate, store it
#   scripts/create-vault-tls.sh --renew  a new server certificate from the same CA (it lasts 825 days)
# - CA key and certificate: ~/amonsul-backup/vault-ca/ (key 0600; keep a copy in KeePassXC).
# - The CA certificate (public) goes to terraform/vault/vault-ca.pem: commit it; the Terraform provider,
#   External Secrets and cert-manager trust Vault through it.
# - Server key and certificate: SSM /<prefix>/vault/tls-key and /<prefix>/vault/tls-cert (SecureString),
#   which scripts/configure-vault.sh installs on the Vault host. The key never touches a command line.
# The certificate names Vault's private address, 127.0.0.1 (the SSM port forward) and localhost.
set -Eeuo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=lib/tf.sh
source "$repo_root/scripts/lib/tf.sh"
permanent_dir="$repo_root/terraform/permanent"
region=${AWS_REGION:-${AWS_DEFAULT_REGION:-us-east-1}}
ca_dir=${VAULT_CA_DIR:-$HOME/amonsul-backup/vault-ca}
mode=${1:-create}
export AWS_PAGER=""
[[ $mode == create || $mode == --renew ]] || { sed -n '2,13p' "$0" >&2; exit 2; }
for command_name in aws jq openssl terraform; do
  command -v "$command_name" >/dev/null || { echo "ERROR: $command_name is required" >&2; exit 1; }
done

prefix=$(tf "$permanent_dir" output -raw project_prefix)
vault_ip=$(tf "$permanent_dir" output -json service_private_ips | jq -r .vault)
[[ $vault_ip =~ ^[0-9.]+$ ]] || { echo "ERROR: no Vault address in the terraform/permanent outputs" >&2; exit 1; }
key_parameter="/$prefix/vault/tls-key"
cert_parameter="/$prefix/vault/tls-cert"

exists() {
  [[ $(aws ssm describe-parameters --region "$region" --parameter-filters "Key=Name,Values=$1" \
    --query 'length(Parameters)' --output text) == 1 ]]
}
if [[ $mode == create ]] && { exists "$key_parameter" || exists "$cert_parameter"; }; then
  echo "ERROR: $key_parameter or $cert_parameter exists; use --renew for a new certificate" >&2
  exit 1
fi

umask 077
install -d -m 0700 "$ca_dir"
if [[ ! -f $ca_dir/ca.key ]]; then
  [[ $mode == create ]] || { echo "ERROR: no CA in $ca_dir to renew from" >&2; exit 1; }
  openssl ecparam -genkey -name prime256v1 -noout -out "$ca_dir/ca.key"
  openssl req -x509 -new -key "$ca_dir/ca.key" -sha256 -days 3650 -subj "/CN=Amonsul Vault bootstrap CA" \
    -addext "basicConstraints=critical,CA:TRUE,pathlen:0" -addext "keyUsage=critical,keyCertSign,cRLSign" \
    -out "$ca_dir/ca.crt"
  echo "Created the bootstrap CA in $ca_dir (valid 10 years). Copy ca.key into KeePassXC."
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
openssl ecparam -genkey -name prime256v1 -noout -out "$work/vault.key"
openssl req -new -key "$work/vault.key" -subj "/CN=vault.amonsul.internal" -out "$work/vault.csr"
cat > "$work/ext.cnf" <<EXT
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature
extendedKeyUsage = serverAuth
subjectAltName = IP:$vault_ip, IP:127.0.0.1, DNS:localhost, DNS:vault.amonsul.internal
EXT
openssl x509 -req -in "$work/vault.csr" -CA "$ca_dir/ca.crt" -CAkey "$ca_dir/ca.key" -CAcreateserial \
  -sha256 -days 825 -extfile "$work/ext.cnf" -out "$work/vault.crt" 2>/dev/null
openssl verify -CAfile "$ca_dir/ca.crt" "$work/vault.crt" >/dev/null

overwrite=no-overwrite
[[ $mode == --renew ]] && overwrite=overwrite
expires=$(openssl x509 -enddate -noout -in "$work/vault.crt" | cut -d= -f2)
# The values go to the AWS CLI as files (--value file://, from the 0700 work directory), never as
# arguments.
for item in key certificate; do
  parameter=$key_parameter file=$work/vault.key
  [[ $item == certificate ]] && { parameter=$cert_parameter file=$work/vault.crt; }
  aws ssm put-parameter --region "$region" --name "$parameter" --type SecureString "--$overwrite" \
    --description "Vault listener TLS $item, expires $expires" --value "file://$file" >/dev/null
done
install -m 0644 "$ca_dir/ca.crt" "$repo_root/terraform/vault/vault-ca.pem"

echo "Stored the Vault server certificate (until $(openssl x509 -enddate -noout -in "$work/vault.crt" | cut -d= -f2))"
echo "in $cert_parameter and its key in $key_parameter."
echo "Next: commit terraform/vault/vault-ca.pem (first time), then scripts/configure-vault.sh (amonsul up runs it)."
