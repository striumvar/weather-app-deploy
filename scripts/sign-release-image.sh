#!/usr/bin/env bash
# Break-glass: sign a production image with the image signing key by hand (the operator is allowed
# to sign in the key policy, terraform/permanent/cosign.tf). Normally the release job signs.
#   scripts/sign-release-image.sh production-v5.0.17
# CloudTrail records the kms:Sign call.
set -Eeuo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=lib/tf.sh
source "$repo_root/scripts/lib/tf.sh"
tag=${1:?usage: $0 PRODUCTION_TAG}
region=${AWS_REGION:-${AWS_DEFAULT_REGION:-us-east-1}}
export AWS_PAGER=""
[[ $tag =~ ^production-v[0-9]+(\.[0-9]+){1,2}$ ]] || { echo "ERROR: not a production tag: $tag" >&2; exit 2; }
for command_name in aws cosign terraform; do
  command -v "$command_name" >/dev/null || { echo "ERROR: $command_name is required" >&2; exit 1; }
done

prefix=$(tf "$repo_root/terraform/permanent" output -raw project_prefix)
account=$(aws sts get-caller-identity --query Account --output text)
registry="$account.dkr.ecr.$region.amazonaws.com"
repository="$prefix-weather-app"
key="awskms:///alias/$prefix-image-signing"

digest=$(aws ecr describe-images --region "$region" --repository-name "$repository" \
  --image-ids "imageTag=$tag" --query 'imageDetails[0].imageDigest' --output text)
[[ $digest == sha256:* ]] || { echo "ERROR: $repository:$tag not found" >&2; exit 1; }
image="$registry/$repository@$digest"

aws ecr get-login-password --region "$region" | cosign login --username AWS --password-stdin "$registry"
if cosign verify --key "$key" "$image" >/dev/null 2>&1; then
  echo "$tag ($digest) is already signed with $key"
  exit 0
fi
cosign sign --yes --key "$key" "$image"
cosign verify --key "$key" "$image" >/dev/null
echo "Signed $tag ($digest) with $key"
