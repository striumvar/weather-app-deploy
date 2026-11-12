#!/usr/bin/env bash
set -Eeuo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=lib/tf.sh
source "$repo_root/scripts/lib/tf.sh"
region=${AWS_REGION:-${AWS_DEFAULT_REGION:-us-east-1}}
tag=${1:?usage: $0 NEW_TAG [DOCKERFILE]}
dockerfile=${2:-jenkins/agent.Dockerfile}

for command_name in aws docker terraform; do
  command -v "$command_name" >/dev/null 2>&1 || {
    echo "ERROR: required command not found: $command_name" >&2
    exit 1
  }
done

# The terraform/eks output is empty while the platform is down. The repository itself is
# permanent, so JENKINS_AGENT_IMAGE_REPOSITORY can name it directly.
repository=${JENKINS_AGENT_IMAGE_REPOSITORY:-$(tf "$repo_root/terraform/eks" output -raw jenkins_agent_image_repository)}
[[ -n "$repository" ]] || {
  echo "ERROR: no image repository; set JENKINS_AGENT_IMAGE_REPOSITORY while the platform is down" >&2
  exit 1
}
registry=${repository%%/*}

# Tags are immutable (terraform/permanent/ecr.tf); say so clearly instead of failing at the push.
if aws ecr describe-images --region "$region" --repository-name "${repository#*/}" \
  --image-ids "imageTag=$tag" >/dev/null 2>&1; then
  echo "ERROR: $repository:$tag already exists (tags are immutable); use a new tag" >&2
  exit 1
fi

aws ecr get-login-password --region "$region" |
  docker login --username AWS --password-stdin "$registry"

docker build \
  --file "$repo_root/$dockerfile" \
  --tag "$repository:$tag" \
  "$repo_root"
docker push "$repository:$tag"

digest=$(docker inspect --format '{{index .RepoDigests 0}}' "$repository:$tag")
printf 'Published Jenkins agent image: %s:%s@%s\n' "$repository" "$tag" "${digest#*@}"
