#!/usr/bin/env bash
# Refuse to apply terraform/eks unless this exact code was scanned and signed by the Terraform pipeline:
# the terraform/eks tree and terraform/root.hcl, which Terragrunt includes (backend, cache directory).
# Strict on purpose: no override. Break-glass is a manual, CloudTrail-logged cosign sign-blob with the KMS key.
set -Eeuo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=lib/tf.sh
source "$repo_root/scripts/lib/tf.sh"

# Terragrunt settings from the environment (TG_SOURCE, TG_IAM_ROLE, TG_DOWNLOAD_DIR, ...) override the signed
# configuration. scripts/lib/tf.sh sets its two for the one command only, so they are not exported here.
tg_vars=$(compgen -e | grep -E '^(TG_|TERRAGRUNT_)' || true)
if [[ -n $tg_vars ]]; then
  echo "ERROR: Terragrunt variables would change the EKS plan: $(paste -sd' ' <<<"$tg_vars")" >&2
  exit 1
fi

prefix=$(tf "$repo_root/terraform/permanent" output -raw project_prefix)
bucket="$prefix-tfstate-$(aws sts get-caller-identity --query Account --output text)"
key="awskms:///alias/$prefix-cosign"

command -v cosign >/dev/null || { echo "ERROR: cosign is required to verify terraform/eks" >&2; exit 1; }

# The files on disk must be exactly the committed tree, or the signature would not describe them.
if [[ -n $(git -C "$repo_root" status --porcelain -- terraform/eks terraform/root.hcl) ]]; then
  echo "ERROR: terraform/eks or terraform/root.hcl has uncommitted or untracked changes; only pipeline-signed code is applied" >&2
  exit 1
fi

# Terraform also loads files Git ignores (terraform.tfvars, *.auto.tfvars, override files), and the
# signature does not cover them. Non-default values belong in a tracked file, so they are signed.
# Allowed: .terraform/ (providers pinned by the signed lock file) and the plan files platform.sh writes.
unsigned=$(git -C "$repo_root" status --porcelain --ignored -- terraform/eks |
  sed -n 's/^!! //p' | grep -vE '^terraform/eks/(\.terraform/|[^/]*\.tfplan$)' || true)
if [[ -n $unsigned ]]; then
  echo "ERROR: ignored files would change the EKS plan without being signed:" >&2
  sed 's/^/  /' <<<"$unsigned" >&2
  exit 1
fi

# TF_VAR_ environment variables override variable defaults without changing the signed code.
tf_vars=$(compgen -e | grep '^TF_VAR_' || true)
if [[ -n $tf_vars ]]; then
  echo "ERROR: TF_VAR_ variables would change the EKS plan: $(paste -sd' ' <<<"$tf_vars")" >&2
  exit 1
fi

tree=$(git -C "$repo_root" rev-parse HEAD:terraform/eks)
root=$(git -C "$repo_root" rev-parse HEAD:terraform/root.hcl)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
printf '%s\n%s\n' "$tree" "$root" > "$work/eks-tree.txt"

aws s3 cp --only-show-errors "s3://$bucket/signatures/eks/$tree-$root.sig" "$work/eks-tree.sig" 2>/dev/null || {
  echo "ERROR: no pipeline signature for terraform/eks tree $tree with terraform/root.hcl $root; merge to production and run the Terraform pipeline first" >&2
  exit 1
}
cosign verify-blob --key "$key" --insecure-ignore-tlog=true \
  --signature "$work/eks-tree.sig" "$work/eks-tree.txt" >/dev/null 2>&1 || {
  echo "ERROR: the signature for terraform/eks tree $tree with terraform/root.hcl $root does not verify" >&2
  exit 1
}
echo "terraform/eks tree $tree with terraform/root.hcl $root: signed by the Terraform pipeline."
