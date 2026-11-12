#!/usr/bin/env bash
set -Eeuo pipefail

if [[ $# -ne 1 ]]; then
  echo "Usage: $0 GIT_REVISION" >&2
  exit 2
fi

revision=$1
application=${ARGOCD_APPLICATION:-weather-app}
namespace=${ARGOCD_NAMESPACE:-argocd}
app_namespace=${APP_NAMESPACE:-weather-app}
rollout=${ROLLOUT_NAME:-weather-app}
active_service=${ACTIVE_SERVICE:-weather-app}
# The branch the Application tracks: newer commits are fetched from it.
target_branch=${TARGET_BRANCH:-production}
attempts=${ARGOCD_WAIT_ATTEMPTS:-180}
interval=${ARGOCD_WAIT_SECONDS:-5}
problem=""

# True if commit $1 is $revision or has it in its history. Argo CD may sync a newer
# commit of the branch before it ever reports ours; that commit includes our change.
# Fetches the branch when the commit is not known locally yet.
contains_revision() {
  local candidate=$1
  [[ -n "$candidate" ]] || return 1
  [[ "$candidate" == "$revision" ]] && return 0
  git cat-file -e "$candidate^{commit}" 2>/dev/null ||
    git fetch --quiet origin "$target_branch" >/dev/null 2>&1 ||
    return 1
  git merge-base --is-ancestor "$revision" "$candidate" 2>/dev/null
}

rollout_field() {
  kubectl get rollout "$rollout" -n "$app_namespace" -o jsonpath="{$1}" 2>/dev/null || true
}

# Prints why the live state is not the finished release, or nothing when it is: the Rollout has
# seen its current spec and is Healthy, the active Service selects the stable pods, and all of them
# are ready, on both weather nodes, neither holding fewer than half (rounded down). The HPA may set an
# odd count.
live_problem() {
  local generation observed phase stable current replicas active spread
  generation=$(rollout_field .metadata.generation)
  observed=$(rollout_field .status.observedGeneration)
  phase=$(rollout_field .status.phase)
  stable=$(rollout_field .status.stableRS)
  current=$(rollout_field .status.currentPodHash)
  replicas=$(rollout_field .spec.replicas)
  active=$(kubectl get service "$active_service" -n "$app_namespace" \
    -o jsonpath='{.spec.selector.rollouts-pod-template-hash}' 2>/dev/null || true)

  [[ -n "$generation" && "$observed" == "$generation" ]] ||
    { echo "Rollout has not observed generation ${generation:-unknown} yet"; return; }
  [[ "$replicas" =~ ^[0-9]+$ ]] || { echo "Rollout replicas unknown"; return; }
  [[ "$phase" == "Healthy" ]] || { echo "Rollout phase is ${phase:-unknown}"; return; }
  [[ -n "$stable" && "$stable" == "$current" ]] ||
    { echo "stable pods ${stable:-none} are not the current revision ${current:-none}"; return; }
  [[ "$active" == "$stable" ]] ||
    { echo "Service $active_service selects ${active:-nothing}, not the stable pods $stable"; return; }

  spread=$( { kubectl get pods -n "$app_namespace" -l "rollouts-pod-template-hash=$stable" \
      -o jsonpath='{range .items[*]}{.spec.nodeName}{" "}{.status.conditions[?(@.type=="Ready")].status}{"\n"}{end}' \
      2>/dev/null || true; } |
    awk -v replicas="$replicas" '
      $2 == "True" { count[$1]++; total++ }
      END {
        nodes = 0; low = 0
        for (node in count) { nodes++; if (count[node] < int(replicas / 2)) low++; printf "%s=%d ", node, count[node] }
        print (nodes == 2 && low == 0 && total == replicas) ? "ok" : "bad"
      }')
  [[ "$spread" == *ok ]] ||
    { echo "ready stable pods per node: ${spread% *}; expected $replicas over two nodes, at least $(( replicas / 2 )) each"; return; }
}

# The Application fields the loop checks, read in one call per attempt; '|' separates them (none can hold it).
application_fields='{.status.sync.revision}{"|"}{.status.sync.status}{"|"}{.status.health.status}{"|"}{.status.operationState.phase}{"|"}{.status.operationState.syncResult.revision}'

for _ in $(seq 1 "$attempts"); do
  fields=$(kubectl get application "$application" -n "$namespace" -o jsonpath="$application_fields" 2>/dev/null || true)
  IFS='|' read -r observed_revision sync_status health_status operation_phase operation_revision <<<"$fields"

  if [[ "$sync_status" == "Synced" && "$operation_phase" == "Succeeded" ]] &&
     contains_revision "$observed_revision"; then
    # An aborted Rollout (failed smoke analysis) or one past its progress deadline is Degraded
    # while the sync itself stays Succeeded. Only trust it once it has seen the current spec.
    if [[ "$(rollout_field .status.phase)" == "Degraded" &&
          "$(rollout_field .status.observedGeneration)" == "$(rollout_field .metadata.generation)" ]]; then
      echo "ERROR: Rollout $rollout is Degraded: $(rollout_field .status.message)" >&2
      exit 1
    fi
    if [[ "$health_status" == "Healthy" ]]; then
      problem=$(live_problem)
      if [[ -z "$problem" ]]; then
        printf 'Argo CD deployed revision %s (contains %s); Rollout %s serves pods %s on two weather nodes.\n' \
          "$observed_revision" "$revision" "$rollout" "$(rollout_field .status.stableRS)"
        exit 0
      fi
    fi
  fi

  if [[ "$operation_phase" =~ ^(Error|Failed)$ ]] &&
     contains_revision "$operation_revision"; then
    kubectl get application "$application" -n "$namespace" \
      -o jsonpath='{range .status.conditions[*]}{.type}{": "}{.message}{"\n"}{end}' >&2 || true
    echo "ERROR: Argo CD sync failed for revision $operation_revision (contains $revision)" >&2
    exit 1
  fi
  sleep "$interval"
done

echo "ERROR: Argo CD did not complete revision $revision in time${problem:+ ($problem)}" >&2
exit 1
