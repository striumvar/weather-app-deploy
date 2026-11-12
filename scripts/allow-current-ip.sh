#!/usr/bin/env bash
# Add this machine's public IP to public_ui_cidrs (terraform/permanent/operator.auto.tfvars.json).
# Never removes entries; never applies.
set -Eeuo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
operator_vars="$repo_root/scripts/operator-vars.py"

ip=$(curl -fsS --max-time 10 https://checkip.amazonaws.com | tr -d '[:space:]')
[[ $ip =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || { echo "ERROR: unexpected IP: '$ip'" >&2; exit 1; }

python3 "$operator_vars" init >/dev/null
python3 "$operator_vars" add-cidr "$ip/32"
cat <<NEXT
Review, then apply each saved plan (amonsul up does this itself):
  terragrunt --working-dir terraform/permanent plan -out=$PWD/ips.tfplan
  terragrunt --working-dir terraform/eks plan -out=$PWD/eks-ips.tfplan   # only while EKS is up
NEXT
