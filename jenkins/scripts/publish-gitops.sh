#!/usr/bin/env bash
# Deploys an image tag to an environment through Git: commits the tag to the environment's
# release-state file on the environment's branch, waits for Argo CD, and pushes a rollback commit
# if the release does not come up.
#   publish-gitops.sh production production-v5.0.20   values-production.yaml on production
# Runs only from the production definition of the release job (RELEASE_BRANCH=production).
set -Eeuo pipefail

if [[ $# -ne 2 ]]; then
  echo "Usage: $0 production IMAGE_TAG" >&2
  exit 2
fi

environment=$1
image_tag=$2
scripts_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
repo_root=$(cd "$scripts_dir/../.." && pwd)

case $environment in
  production) target_branch=production; application=weather-app; app_namespace=weather-app ;;
  *) echo "ERROR: unknown environment: $environment" >&2; exit 2 ;;
esac
values_path="gitops/charts/weather-app/values-$environment.yaml"

for command_name in git kubectl python3; do
  command -v "$command_name" >/dev/null 2>&1 || {
    echo "ERROR: required command not found: $command_name" >&2
    exit 1
  }
done

[[ -n "${GITLAB_USERNAME:-}" && -n "${GITLAB_TOKEN:-}" ]] || {
  echo "ERROR: the GitLab push credential was not injected" >&2
  exit 1
}

branch=$(git -C "$repo_root" branch --show-current)
source_branch="${RELEASE_BRANCH:-${gitlabSourceBranch:-${BRANCH_NAME:-$branch}}}"
[[ "$source_branch" == "production" ]] || {
  echo "ERROR: GitOps promotion is only allowed from the production branch" >&2
  exit 1
}

work=$(mktemp -d)
askpass_file="$work/askpass"
cleanup() {
  git -C "$repo_root" worktree remove --force "$work/target" >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap cleanup EXIT
cat > "$askpass_file" <<'ASKPASS'
#!/usr/bin/env sh
case "$1" in
  *Username*) printf '%s\n' "$GITLAB_USERNAME" ;;
  *Password*) printf '%s\n' "$GITLAB_TOKEN" ;;
  *) exit 1 ;;
esac
ASKPASS
chmod 0700 "$askpass_file"
export GIT_ASKPASS="$askpass_file"
export GIT_TERMINAL_PROMPT=0

# The environment's branch, fresh from GitLab, in its own worktree: the scripts keep running from the
# production checkout whatever the target branch holds.
git -C "$repo_root" fetch --quiet origin "$target_branch"
git -C "$repo_root" worktree add --quiet --detach "$work/target" FETCH_HEAD
cd "$work/target"
git config user.name "Jenkins"
git config user.email "jenkins@amonsul.org"
[[ -f $values_path ]] || { echo "ERROR: $target_branch has no $values_path" >&2; exit 1; }

# Pushes HEAD to the target branch. If the branch moved since the fetch, rebases HEAD onto it and
# tries again. A rebase conflict means another release changed the same state.
# Callers use it with ||, which turns set -e off inside, so every step is checked here.
push_to_target() {
  local attempt
  for attempt in 1 2 3; do
    git push origin "HEAD:$target_branch" && return 0
    (( attempt < 3 )) || break
    echo "Push to $target_branch rejected (attempt $attempt); rebasing onto the current $target_branch." >&2
    if ! git fetch origin "$target_branch"; then
      echo "ERROR: could not fetch $target_branch" >&2
      return 1
    fi
    if ! git rebase FETCH_HEAD; then
      git rebase --abort || true
      echo "ERROR: rebase onto $target_branch conflicts; another release may have landed" >&2
      return 1
    fi
  done
  echo "ERROR: push to $target_branch still rejected after 3 attempts" >&2
  return 1
}

wait_for_argocd() {
  ARGOCD_APPLICATION=$application APP_NAMESPACE=$app_namespace TARGET_BRANCH=$target_branch \
    "$scripts_dir/wait-for-argocd.sh" "$1"
}

previous_tag=$(python3 "$scripts_dir/update-release.py" "$environment" "$values_path" "$image_tag")
git add "$values_path"
git diff --cached --quiet && {
  echo "ERROR: $environment release state did not change" >&2
  exit 1
}

git commit --quiet -m "Deploy $image_tag to $environment, replacing $previous_tag"
push_to_target || {
  echo "ERROR: $image_tag was not published; $target_branch is unchanged" >&2
  exit 1
}
gitops_revision=$(git rev-parse HEAD)

if wait_for_argocd "$gitops_revision"; then
  printf 'Promotion to %s completed through Argo CD: %s\n' "$environment" "$image_tag"
  exit 0
fi

echo "Argo CD promotion failed; publishing a GitOps rollback." >&2
git revert --no-commit "$gitops_revision"
git commit --quiet -m "Rollback failed deployment of $image_tag to $environment"
push_to_target || {
  echo "ERROR: the rollback of $image_tag could not be pushed; $image_tag is live; manual recovery is required" >&2
  exit 1
}
rollback_revision=$(git rev-parse HEAD)

if ! wait_for_argocd "$rollback_revision"; then
  echo "ERROR: automatic Argo CD rollback also failed; manual recovery is required" >&2
  exit 1
fi

echo "ERROR: $image_tag failed and Argo CD rolled back to $rollback_revision" >&2
exit 1
