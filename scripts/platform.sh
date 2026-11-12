#!/usr/bin/env bash
# One command per direction for the whole platform: scripts/platform.sh up|down
# Every Terraform change is planned to a file and applied without prompting, unless the plan contains an unexpected action.
# Safe to re-run after an interruption: finished steps plan "no changes" and are skipped.
set -Eeuo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=lib/tf.sh
source "$repo_root/scripts/lib/tf.sh"
permanent_dir="$repo_root/terraform/permanent"
eks_dir="$repo_root/terraform/eks"
operator_vars="$repo_root/scripts/operator-vars.py"
region=${AWS_REGION:-${AWS_DEFAULT_REGION:-us-east-1}}
log_dir=${AMONSUL_LOG_DIR:-$HOME/gitlab/agent-event-logs}
mkdir -p "$log_dir"
# shellcheck source=lib/progress.sh
source "$repo_root/scripts/lib/progress.sh"

step() { progress_step "$@"; }
die() { echo "ERROR: $*" >&2; exit 1; }

# plan_and_apply DIR NAME ALLOWED_ACTIONS [plan args...]
# No prompt: applies the saved plan unless it contains an action outside ALLOWED_ACTIONS
# (for example a delete or replace during up). Returns 1 only if the apply itself fails.
# "forget" (a removed block) drops an object from the state and leaves it as it is.
plan_and_apply() {
  local dir=$1 name=$2 allowed=$3 status=0 unexpected plan_log plan_file
  shift 3
  plan_log="$log_dir/$name-plan-$(date +%F-%H%M%S).log"
  # Not in DIR: Terragrunt runs a copy of a unit, and a new file in DIR would be copied too.
  plan_file=$(mktemp --suffix ".$name.tfplan")
  progress_note "planning $name (full plan: $plan_log)"
  tf "$dir" plan -input=false -no-color -detailed-exitcode \
    -out="$plan_file" "$@" >"$plan_log" 2>&1 || status=$?
  case $status in
    0) rm -f "$plan_file"; echo "$name: no changes."; return 0 ;;
    2) ;;
    *) rm -f "$plan_file"; tail -20 "$plan_log" >&2; die "$name: plan failed (full output: $plan_log)" ;;
  esac
  grep -E '^Plan:' "$plan_log"
  unexpected=$(tf "$dir" show -json "$plan_file" | jq -r --arg ok "$allowed" '
    ($ok | split(" ")) as $allowed
    | .resource_changes[]
    | select(.change.actions != ["no-op"])
    | select((.change.actions | length) > 1 or ((.change.actions[0] | IN($allowed[])) | not))
    | "\(.change.actions | join("+")) \(.address)"')
  if [[ -n $unexpected ]]; then
    rm -f "$plan_file"
    echo "$unexpected" >&2
    die "$name: the plan contains actions other than '$allowed'; nothing was applied (full plan: $plan_log)"
  fi
  if ! tf "$dir" apply -input=false "$plan_file" 2>&1 | tee "$log_dir/$name-apply-$(date +%F-%H%M%S).log"; then
    rm -f "$plan_file"
    return 1
  fi
  rm -f "$plan_file"
}

# edge_enabled and the operator CIDRs live in terraform/permanent/operator.auto.tfvars.json.
set_edge() {
  python3 "$operator_vars" init >/dev/null
  python3 "$operator_vars" set-edge "$1"
}

# The bucket terraform/state creates: <prefix>-tfstate-<account>.
state_bucket() {
  tf "$permanent_dir" output -raw state_bucket
}

instance_ids() {
  tf "$permanent_dir" output -json service_instance_ids | jq -r '.[]'
}

wait_for_ssm_online() {
  local ids online
  mapfile -t ids < <(instance_ids)
  progress_detail "hosts online in Systems Manager"
  for attempt in $(seq 1 60); do
    online=$(aws ssm describe-instance-information --region "$region" \
      --filters "Key=InstanceIds,Values=$(IFS=,; echo "${ids[*]}")" \
      --query "length(InstanceInformationList[?PingStatus=='Online'])" --output text)
    if [[ $online == "${#ids[@]}" ]]; then
      echo "All ${#ids[@]} hosts are online in Systems Manager."
      return 0
    fi
    (( attempt % 3 == 0 )) && progress_note "$online of ${#ids[@]} hosts online in Systems Manager"
    sleep 10
  done
  die "hosts were not online in Systems Manager after 10 minutes"
}

cluster_name() {
  tf "$eks_dir" output -raw cluster_name 2>/dev/null ||
    echo "$(tf "$permanent_dir" output -raw project_prefix)-cluster"
}

# Gateway records (apex, www, dev, env-<name>) that alias a load balancer which no
# longer exists. They are dead anyway, and external-dns cannot take them over: the apex was written by
# hand before external-dns owned it, and a record without its ownership TXT is never touched by it.
remove_dangling_weather_aliases() {
  local zone domain live records
  zone=$(tf "$permanent_dir" output -raw public_zone_id)
  domain=$(tf "$permanent_dir" output -raw domain_name)
  live=$(aws elbv2 describe-load-balancers --region "$region" --query 'LoadBalancers[].DNSName' --output json)
  records=$(aws route53 list-resource-record-sets --hosted-zone-id "$zone" --output json |
    jq -c --arg domain "$domain." --argjson live "$live" '
      ($live | map(ascii_downcase)) as $lbs
      | .ResourceRecordSets[]
      | select(.Type == "A" or .Type == "AAAA")
      | select(.Name == $domain or .Name == ("www." + $domain)
               or .Name == ("dev." + $domain) or (.Name | startswith("env-") and endswith("." + $domain)))
      | select(.AliasTarget != null)
      | select((.AliasTarget.DNSName | ascii_downcase | rtrimstr(".") | ltrimstr("dualstack.")) as $t
               | $lbs | index($t) | not)')
  [[ -n $records ]] || return 0
  while read -r record; do
    echo "Removing dangling alias $(jq -r '"\(.Name) \(.Type) -> \(.AliasTarget.DNSName)"' <<<"$record")"
    aws route53 change-resource-record-sets --hosted-zone-id "$zone" \
      --change-batch "$(jq -c '{Changes: [{Action: "DELETE", ResourceRecordSet: .}]}' <<<"$record")" >/dev/null
  done <<<"$records"
}

# Load balancers the AWS Load Balancer Controller made for this cluster (Gateway or Ingress): it tags
# each with elbv2.k8s.aws/cluster. Read from ELB itself, which unlike the tagging API never lists a
# load balancer that was just deleted.
k8s_load_balancers() {
  local cluster arns
  cluster=$(cluster_name)
  arns=$(aws elbv2 describe-load-balancers --region "$region" --query 'LoadBalancers[].LoadBalancerArn' --output text)
  [[ -n $arns ]] || return 0
  # describe-tags takes at most 20 load balancers per call.
  xargs -n 20 aws elbv2 describe-tags --region "$region" \
    --query "TagDescriptions[?Tags[?Key=='elbv2.k8s.aws/cluster' && Value=='$cluster']].ResourceArn" \
    --output text --resource-arns <<<"$arns"
}

retry_http() {
  local url=$1 expected=$2 code=""
  for _ in $(seq 1 12); do
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$url" || true)
    [[ $code == "$expected" ]] && break
    sleep 10
  done
  echo "$code $url (expected $expected)"
  [[ $code == "$expected" ]]
}

verify_up() {
  local domain sync="" failed=0
  domain=$(tf "$permanent_dir" output -raw domain_name)
  progress_detail "weather-app Synced and Healthy"
  for attempt in $(seq 1 60); do
    sync=$(kubectl get application weather-app -n argocd \
      -o jsonpath='{.status.sync.status} {.status.health.status}' 2>/dev/null || true)
    [[ $sync == "Synced Healthy" ]] && break
    (( attempt % 3 == 0 )) && progress_note "weather-app: ${sync:-not there yet}; $(progress_argocd_summary)"
    sleep 10
  done
  echo "Argo CD: $sync"
  [[ $sync == "Synced Healthy" ]] || failed=1
  kubectl get pods -n weather-app -l app=weather-app -o wide
  kubectl get pods -n istio-system
  # Internal certificates: cert-manager, Vault's PKI and the AppRole secret from External Secrets.
  kubectl wait --for=create certificate/vault-issuer-check -n cert-manager --timeout=5m >/dev/null 2>&1 &&
    kubectl wait --for=condition=Ready certificate/vault-issuer-check -n cert-manager --timeout=5m >/dev/null 2>&1 &&
    echo "cert-manager: the Vault issuer issued vault-issuer-check" ||
    echo "WARNING: certificate cert-manager/vault-issuer-check is not Ready (kubectl describe certificate -n cert-manager)" >&2
  retry_http "https://$domain/healthz" 200 || failed=1
  retry_http "https://$domain/metrics" 403 || failed=1
  retry_http "https://gitlab.$domain" 302 || failed=1
  retry_http "https://jenkins.$domain/login" 200 || failed=1
  retry_http "https://grafana.$domain/login" 200 || failed=1
  [[ $failed == 0 ]] || die "verification failed (see above); the alerts stay silenced until the silence ends"
  "$repo_root/scripts/monitoring-silence.sh" end ||
    echo "WARNING: could not end the bring-up silence; it ends by itself" >&2
  echo "Platform is up and verified."
}

verify_down() {
  local states nat lbs clusters acls ids
  mapfile -t ids < <(instance_ids)
  states=$(aws ec2 describe-instances --region "$region" --instance-ids "${ids[@]}" \
    --query 'Reservations[].Instances[].State.Name' --output text)
  nat=$(aws ec2 describe-nat-gateways --region "$region" --filter Name=state,Values=available,pending \
    --query 'NatGateways[].NatGatewayId' --output text)
  lbs=$(aws elbv2 describe-load-balancers --region "$region" --query 'LoadBalancers[].LoadBalancerName' --output text)
  clusters=$(aws eks list-clusters --region "$region" --query clusters --output text)
  # The shared web ACL is permanent (its ARN is in the Gateway configuration); any other is a leftover.
  acls=$(aws wafv2 list-web-acls --scope REGIONAL --region "$region" --output json |
    jq -r --arg keep "$(tf "$permanent_dir" output -raw waf_acl_name)" \
      '[.WebACLs[].Name | select(. != $keep)] | join(" ")')
  echo "Hosts: $states"
  echo "NAT: ${nat:-none}  Load balancers: ${lbs:-none}  EKS: ${clusters:-none}  Web ACLs: ${acls:-none}"
  [[ -z $nat && -z $lbs && -z $clusters && -z $acls ]] || die "billable resources are still present"
  [[ $(tr -s '[:space:]' '\n' <<<"$states" | sort -u | tr -d '\n') == stopped ]] || die "not all hosts are stopped"
  echo "Platform is down. Nothing billable is left running."
}

# Secrets the bring-up reads on the hosts. Missing ones would stop it halfway, with the edge and
# EKS already billing; check the names (never the values) first.
check_parameters() {
  local prefix missing
  prefix=$(tf "$permanent_dir" output -raw project_prefix)
  missing=$(for name in jenkins/gitlab-checkout-token jenkins/gitlab-push-token jenkins/gitlab-webhook-secret \
      slack/bot-token monitoring/smtp-password vault/tls-cert vault/tls-key; do
    [[ $(aws ssm describe-parameters --region "$region" --parameter-filters "Key=Name,Values=/$prefix/$name" \
      --query 'length(Parameters)' --output text) == 1 ]] || echo "/$prefix/$name"
  done)
  [[ -z $missing ]] || die "missing SSM parameters (create them first; GitLab tokens: scripts/gitlab-project-tokens.sh create;
Vault TLS: scripts/create-vault-tls.sh):
$missing"
  echo "All required SSM parameters exist."
  local name expires
  for name in gitlab-checkout-token gitlab-push-token; do
    expires=$(aws ssm describe-parameters --region "$region" --parameter-filters "Key=Name,Values=/$prefix/jenkins/$name" \
      --query 'Parameters[0].Description' --output text | sed -n 's/.*expires \([0-9-]*\).*/\1/p')
    if [[ -n $expires && $(date -d "$expires" +%s) -lt $(date -d '+30 days' +%s) ]]; then
      echo "WARNING: $name expires $expires; renew it: scripts/gitlab-project-tokens.sh rotate" >&2
    fi
  done
}

up() {
  step "Required secrets"
  check_parameters

  step "Operator IP"
  "$repo_root/scripts/allow-current-ip.sh"

  step "Edge: NAT, services ALB, DNS records, WAF"
  set_edge true
  # The Terraform pipeline reads the same variables from the state bucket.
  aws s3 cp --only-show-errors "$permanent_dir/operator.auto.tfvars.json" \
    "s3://$(state_bucket)/config/operator.auto.tfvars.json"
  plan_and_apply "$permanent_dir" edge-on "create update read forget" ||
    die "edge apply failed"

  # EKS needs only the edge (its nodes reach out through the NAT), so it is created while the service
  # hosts start and Vault and monitoring are configured.
  step "EKS (in the background) and the service hosts"
  "$repo_root/scripts/verify-eks-signature.sh"
  local eks_log eks_pid
  eks_log="$log_dir/eks-up-$(date +%F-%H%M%S).log"
  plan_and_apply "$eks_dir" eks "create update read" >"$eks_log" 2>&1 &
  eks_pid=$!
  progress_note "EKS: plan and apply in the background (log: $eks_log)"
  "$repo_root/scripts/amonsul" hosts-up
  wait_for_ssm_online

  step "Vault over TLS"
  "$repo_root/scripts/configure-vault.sh"

  step "Monitoring stack"
  "$repo_root/scripts/configure-monitoring.sh"
  # Until the bring-up is verified every cluster rule would fire; the silence ends at Verify, or by
  # itself after 90 minutes if the bring-up stops halfway.
  "$repo_root/scripts/monitoring-silence.sh" start 90 "amonsul up" ||
    echo "WARNING: could not silence the alerts; expect notifications during the bring-up" >&2

  step "EKS"
  progress_detail "the EKS apply (log: $eks_log)"
  wait "$eks_pid" || { tail -30 "$eks_log" >&2; die "EKS apply failed (full output: $eks_log)"; }
  grep -E '^Plan:|Apply complete' "$eks_log" || true
  aws eks update-kubeconfig --region "$region" --name "$(cluster_name)" >/dev/null
  kubectl get ds aws-node -n kube-system -o yaml | grep -F 'enable-network-policy=true' >/dev/null ||
    die "VPC CNI NetworkPolicy enforcement is off"
  # The cluster configuration carries facts from the Terraform outputs; they must match this bring-up.
  python3 "$repo_root/scripts/render-infra-values.py" --check ||
    die "the generated values differ from the Terraform outputs: run scripts/render-infra-values.py, commit, merge"

  step "Weather DNS"
  remove_dangling_weather_aliases

  step "Cluster bootstrap"
  "$repo_root/scripts/bootstrap-cluster.sh" 2>&1 | tee "$log_dir/bootstrap-$(date +%F-%H%M).log"

  step "Verify"
  verify_up
}

down() {
  local cluster
  cluster=$(cluster_name)

  # The hosts stop at the end, so the silence only has to cover the teardown.
  "$repo_root/scripts/monitoring-silence.sh" start 60 "amonsul down" ||
    echo "WARNING: could not silence the alerts (see the error above)" >&2

  if aws eks describe-cluster --region "$region" --name "$cluster" >/dev/null 2>&1; then
    step "Remove the cluster add-ons that own AWS resources"
    aws eks update-kubeconfig --region "$region" --name "$cluster" >/dev/null
    kubectl delete application root -n argocd --wait=true --ignore-not-found
    # The apps first (external-dns removes their records), then the Gateway, whose ALB goes with it.
    # The environments go with their ApplicationSet (foreground: it waits for every env-<name>).
    progress_note "deleting the environments (ApplicationSet environments; up to 10 minutes)"
    kubectl delete applicationset environments -n argocd --cascade=foreground --wait=true --timeout=10m --ignore-not-found
    progress_note "deleting weather-app and developer-hub (Argo CD removes their resources first; up to 10 minutes)"
    kubectl delete application weather-app developer-hub -n argocd --wait=true --timeout=10m --ignore-not-found
    progress_note "deleting weather-gateway (its load balancer goes with it; up to 10 minutes)"
    kubectl delete application weather-gateway -n argocd --wait=true --timeout=10m --ignore-not-found
    progress_detail "the cluster's load balancers to go"
    local remaining
    for attempt in $(seq 1 60); do
      remaining=$(k8s_load_balancers)
      [[ -z $remaining ]] && break
      (( attempt % 3 == 0 )) && progress_note "load balancers still there: $(wc -w <<<"$remaining")"
      sleep 10
    done
    [[ -z $(k8s_load_balancers) ]] || die "Kubernetes load balancers still exist after 10 minutes"
    # external-dns deleted its records with the routes; anything still aliasing the ALB is dangling.
    remove_dangling_weather_aliases
    # The load balancer controller and external-dns stay until the cluster goes: the ALB is gone and
    # nothing else they own outlives the cluster.
    local prefix
    prefix=$(tf "$permanent_dir" output -raw project_prefix)
    aws ssm delete-parameters --region "$region" \
      --names "/$prefix/jenkins/kubernetes-token" "/$prefix/jenkins/kubernetes-terraform-token" \
              "/$prefix/jenkins/kubernetes-release-token" >/dev/null
  fi

  step "EKS destroy"
  plan_and_apply "$eks_dir" eks-destroy "delete read" -destroy || die "EKS destroy failed"
  [[ -z $(aws ec2 describe-security-groups --region "$region" --filters Name=tag-key,Values=elbv2.k8s.aws/cluster \
    --query 'SecurityGroups[].GroupId' --output text) ]] || die "load balancer controller security groups are left"

  step "Service hosts"
  "$repo_root/scripts/amonsul" hosts-down

  step "Edge off"
  set_edge false
  plan_and_apply "$permanent_dir" edge-off "delete update read forget" || die "edge destroy failed"

  step "Verify"
  verify_down
}

case ${1:-} in
  up) progress_start "amonsul up"; up ;;
  down) progress_start "amonsul down"; down ;;
  *) echo "Usage: $0 up|down" >&2; exit 2 ;;
esac
