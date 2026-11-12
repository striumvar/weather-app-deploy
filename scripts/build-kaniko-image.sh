#!/usr/bin/env bash
# Builds the kaniko image the app pipeline builds container images with (no privileges needed) and
# pushes it to the Jenkins image repository: scripts/build-kaniko-image.sh NEW_TAG
#
# Upstream kaniko was archived in June 2025; Chainguard maintains the fork but publishes no images.
# This builds the fork's own debug target (executor, ECR credential helper, busybox shell for Jenkins)
# from a pinned tag, and refuses the tag if it no longer points at the pinned commit.
set -Eeuo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=lib/tf.sh
source "$repo_root/scripts/lib/tf.sh"
region=${AWS_REGION:-${AWS_DEFAULT_REGION:-us-east-1}}
tag=${1:?usage: $0 NEW_TAG}
kaniko_repo=https://github.com/chainguard-dev/kaniko.git
kaniko_tag=v1.25.21
kaniko_commit=9af1c2763253dd41c56348bf9979d6d0777f1489
export AWS_PAGER=""

for command_name in aws docker git terraform; do
  command -v "$command_name" >/dev/null 2>&1 || { echo "ERROR: required command not found: $command_name" >&2; exit 1; }
done

repository=${JENKINS_AGENT_IMAGE_REPOSITORY:-$(tf "$repo_root/terraform/eks" output -raw jenkins_agent_image_repository)}
[[ -n "$repository" ]] || { echo "ERROR: no image repository; set JENKINS_AGENT_IMAGE_REPOSITORY while the platform is down" >&2; exit 1; }
if aws ecr describe-images --region "$region" --repository-name "${repository#*/}" \
  --image-ids "imageTag=$tag" >/dev/null 2>&1; then
  echo "ERROR: $repository:$tag already exists; use a new tag" >&2
  exit 1
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
git clone --quiet --depth 1 --branch "$kaniko_tag" "$kaniko_repo" "$work/kaniko"
actual=$(git -C "$work/kaniko" rev-parse HEAD)
[[ $actual == "$kaniko_commit" ]] || {
  echo "ERROR: $kaniko_tag is $actual, expected $kaniko_commit; check the fork before trusting it" >&2
  exit 1
}

aws ecr get-login-password --region "$region" | docker login --username AWS --password-stdin "${repository%%/*}"
docker build --target kaniko-debug \
  --label "org.opencontainers.image.source=$kaniko_repo" \
  --label "org.opencontainers.image.revision=$kaniko_commit" \
  --file "$work/kaniko/deploy/Dockerfile" --tag "$repository:$tag" "$work/kaniko"
docker push "$repository:$tag"
digest=$(docker inspect --format '{{index .RepoDigests 0}}' "$repository:$tag")
printf 'Published kaniko image: %s:%s@%s\nPin it: scripts/pin-jenkins-images.sh\n' "$repository" "$tag" "${digest#*@}"
