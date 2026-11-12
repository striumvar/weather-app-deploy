#!/usr/bin/env bash
# Pins every Jenkins image the Jenkinsfiles name by tag to the digest that tag has in ECR now:
#   scripts/pin-jenkins-images.sh          rewrite the references (review with git diff, then commit)
#   scripts/pin-jenkins-images.sh --check  fail if a reference has no digest or a different one
# A reference looks like <account>.dkr.ecr.<region>.amazonaws.com/<repo>:<tag>[@sha256:<digest>].
set -Eeuo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
mode=${1:-pin}
export AWS_PAGER=""
pattern='[0-9]{12}\.dkr\.ecr\.[a-z0-9-]+\.amazonaws\.com/[a-z0-9._/-]+:[A-Za-z0-9._-]+(@sha256:[0-9a-f]{64})?'
mapfile -t files < <(cd "$repo_root" && git ls-files | grep -E '(^|/)Jenkinsfile[^/]*$')
status=0

for file in "${files[@]}"; do
  while read -r ref; do
    [[ -n $ref ]] || continue
    image=${ref%@*}; pinned=${ref#"$image"}; pinned=${pinned#@}
    registry=${image%%/*}; region=$(cut -d. -f4 <<<"$registry")
    path=${image#*/}; repository=${path%:*}; tag=${path##*:}
    current=$(aws ecr describe-images --region "$region" --repository-name "$repository" \
      --image-ids "imageTag=$tag" --query 'imageDetails[0].imageDigest' --output text 2>/dev/null || true)
    if [[ $current != sha256:* ]]; then
      echo "ERROR: $file: $image does not exist in ECR (build it first)" >&2
      status=1
      continue
    fi
    if [[ $mode == --check ]]; then
      if [[ $pinned != "$current" ]]; then
        echo "ERROR: $file: $image is pinned to ${pinned:-nothing}, ECR has $current" >&2
        status=1
      fi
    elif [[ $pinned != "$current" ]]; then
      sed -i "s|$ref|$image@$current|g" "$repo_root/$file"
      echo "$file: $image -> $current"
    fi
  done < <(grep -oE "$pattern" "$repo_root/$file" | sort -u)
done
exit $status
