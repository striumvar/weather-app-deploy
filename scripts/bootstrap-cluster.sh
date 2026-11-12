#!/usr/bin/env bash
set -Eeuo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=lib/tf.sh
source "$repo_root/scripts/lib/tf.sh"
eks_dir="$repo_root/terraform/eks"
permanent_dir="$repo_root/terraform/permanent"
region=${AWS_REGION:-${AWS_DEFAULT_REGION:-us-east-1}}
# shellcheck source=lib/progress.sh
source "$repo_root/scripts/lib/progress.sh"

required=(aws base64 helm jq kubectl sed terraform)
for command_name in "${required[@]}"; do
  command -v "$command_name" >/dev/null 2>&1 || {
    echo "ERROR: required command not found: $command_name" >&2
    exit 1
  }
done

cluster_name=$(tf "$eks_dir" output -raw cluster_name)
project_prefix=$(tf "$permanent_dir" output -raw project_prefix)
jenkins_token_parameter="/$project_prefix/jenkins/kubernetes-token"
jenkins_terraform_token_parameter="/$project_prefix/jenkins/kubernetes-terraform-token"
jenkins_release_token_parameter="/$project_prefix/jenkins/kubernetes-release-token"

# Every CI image the Jenkinsfiles name must exist in ECR at the digest they pin.
"$repo_root/scripts/pin-jenkins-images.sh" --check || {
  echo "ERROR: build the CI images and pin them (scripts/pin-jenkins-images.sh) before cluster bootstrap" >&2
  exit 1
}

aws eks update-kubeconfig --region "$region" --name "$cluster_name" >/dev/null

kubectl create namespace argocd \
  --dry-run=client \
  -o yaml |
  kubectl apply -f -

progress_note "installing External Secrets (helm waits for its pods; usually 1-2 minutes, at most 10)"
# Seed only: Argo CD needs ESO for its repo credential. The external-secrets Application owns it afterwards.
# Both seeds come from the projects' OCI copies on ghcr.io (same chart versions as the Applications):
# their GitHub release downloads answered 504 for long stretches on 2026-11-08 and 2026-11-09.
helm upgrade --install external-secrets oci://ghcr.io/external-secrets/charts/external-secrets --version 2.6.0 --namespace external-secrets --create-namespace -f "$repo_root/gitops/values/external-secrets.yaml" --wait --timeout 10m

kubectl apply -f "$repo_root/gitops/manifests/external-secrets-vault.yaml"

kubectl wait \
  --for=condition=Ready \
  clustersecretstore/amonsul-vault \
  --timeout=120s

kubectl wait \
  --for=condition=Ready \
  externalsecret/weather-app-repository \
  --namespace argocd \
  --timeout=120s

# Seed only: the argocd Application owns Argo CD afterwards.
progress_note "installing Argo CD (helm waits for its pods; usually 2-3 minutes, at most 10)"
helm upgrade --install argocd oci://ghcr.io/argoproj/argo-helm/argo-cd --version 10.1.3 --namespace argocd -f "$repo_root/gitops/values/argocd.yaml" --wait --timeout 10m

# Seed only: allow-mesh, before anything can put the argocd namespace in the mesh. Argo CD's own
# NetworkPolicies admit only its pods, and in the mesh the kubelet's probes arrive from 169.254.7.127,
# which only allow-mesh admits. istio-mesh applies it at wave -1, yet the 2026-11-08 bring-up ended
# with the namespace in the mesh and no policy: the repo-server failed its probes and every sync
# after it stalled. The istio-mesh Application owns it afterwards (Prune=false, Delete=false).
kubectl apply -f "$repo_root/gitops/manifests/argocd-allow-mesh.yaml"

# Seed only: Applications need their AppProject to exist; the argocd-projects Application owns them afterwards.
kubectl apply -f "$repo_root/gitops/projects/"
kubectl apply -f "$repo_root/gitops/root.yaml"


# The Gateway's address, or what it is still waiting for. kubectl errors are shown, not hidden.
gateway_summary() {
  local out rc=0
  out=$(kubectl get gateways.gateway.networking.k8s.io weather --namespace weather-gateway -o json 2>&1) || rc=$?
  if (( rc != 0 )); then
    case $out in
      *NotFound*) echo "Gateway: not created yet" ;;
      *"doesn't have a resource type"*) echo "Gateway: the Gateway API CRDs are not installed yet" ;;
      *) echo "Gateway: $(tail -1 <<<"$out" | cut -c1-160)" ;;
    esac
    return 0
  fi
  jq -r '"Gateway: Programmed=\([.status.conditions[]? | select(.type == "Programmed") | .status][0] // "Unknown"), address=\(.status.addresses[0].value // "none yet")"' <<<"$out"
}

# On a fresh cluster Argo CD first syncs its waves (CRDs, mesh, Kyverno, cert-manager's Vault issuer),
# then the load balancer controller, then the Gateway; AWS then needs 3-5 minutes for the ALB. Status
# every 30 seconds, for up to 20 minutes.
echo "Waiting for the Weather App ALB (Gateway weather-gateway/weather); usually 10-15 minutes on a fresh cluster..."
progress_detail "the Weather App ALB"
weather_alb=""
for attempt in $(seq 1 240); do
  # Full resource name: Istio also defines a Gateway kind, and "kubectl get gateway" resolves to it.
  weather_alb=$(kubectl get gateways.gateway.networking.k8s.io weather --namespace weather-gateway \
    --output jsonpath='{.status.addresses[0].value}' 2>/dev/null || true)
  [[ -n "$weather_alb" ]] && break
  (( attempt % 6 == 0 )) && progress_note "$(progress_argocd_summary); $(gateway_summary)"
  sleep 5
done
[[ -n "$weather_alb" ]] || {
  echo "ERROR: the Weather Gateway did not receive an ALB address in 20 minutes. Last state:" >&2
  echo "  $(progress_argocd_summary); $(gateway_summary)" >&2
  exit 1
}
# external-dns owns the weather records (policy sync, TXT owner amonsul-eks): it points them at this ALB.
echo "Weather App ALB: $weather_alb (DNS by external-dns)"


read_service_account_token() {
  local namespace=$1 secret_name=$2 encoded_token=""
  for _ in $(seq 1 60); do
    encoded_token=$(kubectl get secret "$secret_name" -n "$namespace" \
      -o jsonpath='{.data.token}' 2>/dev/null || true)
    [[ -n "$encoded_token" ]] && break
    sleep 2
  done
  [[ -n "$encoded_token" ]] || {
    echo "ERROR: Kubernetes did not populate $namespace/$secret_name" >&2
    return 1
  }
  printf '%s' "$encoded_token" | base64 --decode
}

put_token_parameter() {
  local parameter_name=$1 token=$2
  aws ssm put-parameter \
    --region "$region" \
    --name "$parameter_name" \
    --type SecureString \
    --value "$token" \
    --overwrite >/dev/null
}

jenkins_token=$(read_service_account_token ci jenkins-controller-token)
jenkins_terraform_token=$(read_service_account_token ci-terraform jenkins-terraform-controller-token)
jenkins_release_token=$(read_service_account_token ci-release jenkins-release-controller-token)
put_token_parameter "$jenkins_token_parameter" "$jenkins_token"
put_token_parameter "$jenkins_terraform_token_parameter" "$jenkins_terraform_token"
put_token_parameter "$jenkins_release_token_parameter" "$jenkins_release_token"
unset jenkins_token jenkins_terraform_token jenkins_release_token

progress_note "configuring Jenkins (an image rebuild takes 5-10 minutes, the restart up to 15; status every 30 seconds)"
"$repo_root/scripts/configure-jenkins-runtime.sh"

printf 'Cluster bootstrap complete. Argo CD owns delivery and Jenkins uses the agent node.\n'
