#!/usr/bin/env bash
set -Eeuo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=lib/tf.sh
source "$repo_root/scripts/lib/tf.sh"
# shellcheck source=lib/progress.sh
source "$repo_root/scripts/lib/progress.sh"
eks_dir="$repo_root/terraform/eks"
permanent_dir="$repo_root/terraform/permanent"
region=${AWS_REGION:-${AWS_DEFAULT_REGION:-us-east-1}}

cluster_name=$(tf "$eks_dir" output -raw cluster_name)
jenkins_instance=$(tf "$permanent_dir" output -json service_instance_ids | jq -r '.jenkins')
project_prefix=$(tf "$permanent_dir" output -raw project_prefix)
domain_name=$(tf "$permanent_dir" output -raw domain_name)

kubernetes_parameter="/$project_prefix/jenkins/kubernetes-token"
terraform_kubernetes_parameter="/$project_prefix/jenkins/kubernetes-terraform-token"
release_kubernetes_parameter="/$project_prefix/jenkins/kubernetes-release-token"
gitlab_checkout_parameter="/$project_prefix/jenkins/gitlab-checkout-token"
gitlab_push_parameter="/$project_prefix/jenkins/gitlab-push-token"
gitlab_project="mark.etlis/weather-app-deploy"
webhook_parameter="/$project_prefix/jenkins/gitlab-webhook-secret"
slack_parameter="/$project_prefix/slack/bot-token"

controller_payload=$(base64 -w0 "$repo_root/jenkins/controller.yaml")
trigger_payload=$(base64 -w0 "$repo_root/jenkins/init.groovy.d/20-amonsul-app-pipeline.groovy")
dockerfile_payload=$(base64 -w0 "$repo_root/jenkins/Dockerfile")
plugins_payload=$(base64 -w0 "$repo_root/jenkins/plugins.txt")
terraform_job_payload=$(base64 -w0 "$repo_root/jenkins/init.groovy.d/30-amonsul-terraform-pipeline.groovy")
release_job_payload=$(base64 -w0 "$repo_root/jenkins/init.groovy.d/40-amonsul-release-pipeline.groovy")

remote_script=$(cat <<EOF
set -Eeuo pipefail
REGION='$region'
CLUSTER_NAME='$cluster_name'
DOMAIN_NAME='$domain_name'
KUBERNETES_PARAMETER='$kubernetes_parameter'
TERRAFORM_KUBERNETES_PARAMETER='$terraform_kubernetes_parameter'
RELEASE_KUBERNETES_PARAMETER='$release_kubernetes_parameter'
GITLAB_CHECKOUT_PARAMETER='$gitlab_checkout_parameter'
GITLAB_PUSH_PARAMETER='$gitlab_push_parameter'
GITLAB_PROJECT='$gitlab_project'
WEBHOOK_PARAMETER='$webhook_parameter'
SLACK_PARAMETER='$slack_parameter'

install -d -m 0755 /srv/jenkins/casc
install -d -m 0755 -o 1000 -g 1000 /srv/jenkins/home/init.groovy.d

controller_tmp=\$(mktemp)
trigger_tmp=\$(mktemp)
terraform_job_tmp=\$(mktemp)
release_job_tmp=\$(mktemp)
cleanup() { rm -f "\$controller_tmp" "\$trigger_tmp" "\$terraform_job_tmp" "\$release_job_tmp"; }
trap cleanup EXIT

printf '%s' '$controller_payload' | base64 --decode > "\$controller_tmp"
printf '%s' '$trigger_payload' | base64 --decode > "\$trigger_tmp"
printf '%s' '$terraform_job_payload' | base64 --decode > "\$terraform_job_tmp"
printf '%s' '$release_job_payload' | base64 --decode > "\$release_job_tmp"

install -m 0644 -o root -g root "\$controller_tmp" /srv/jenkins/casc/controller.yaml
install -m 0644 -o 1000 -g 1000 "\$trigger_tmp" /srv/jenkins/home/init.groovy.d/20-amonsul-app-pipeline.groovy
install -m 0644 -o 1000 -g 1000 "\$terraform_job_tmp" /srv/jenkins/home/init.groovy.d/30-amonsul-terraform-pipeline.groovy
install -m 0644 -o 1000 -g 1000 "\$release_job_tmp" /srv/jenkins/home/init.groovy.d/40-amonsul-release-pipeline.groovy
# Only the init scripts above: one removed or renamed in the repo goes from the Jenkins home too.
find /srv/jenkins/home/init.groovy.d -maxdepth 1 -name '*amonsul*.groovy' ! -name 20-amonsul-app-pipeline.groovy ! -name 30-amonsul-terraform-pipeline.groovy ! -name 40-amonsul-release-pipeline.groovy -printf 'Removed old init script %f\n' -delete

echo 'PASS: Jenkins configuration files installed'

# The controller image (jenkins/Dockerfile + plugins.txt) was built only at first boot. Rebuild it
# whenever either file changed; a failed build keeps the running image and stops here.
build_dir=/opt/amonsul/jenkins-build
new_build=\$(mktemp -d)
printf '%s' '$dockerfile_payload' | base64 --decode > "\$new_build/Dockerfile"
printf '%s' '$plugins_payload' | base64 --decode > "\$new_build/plugins.txt"
if ! cmp -s "\$new_build/Dockerfile" "\$build_dir/Dockerfile" || ! cmp -s "\$new_build/plugins.txt" "\$build_dir/plugins.txt"; then
  if ! docker build --quiet --tag amonsul-jenkins-controller:local "\$new_build" >/dev/null 2>"\$new_build/build.log"; then
    tail -30 "\$new_build/build.log" >&2
    echo 'ERROR: the Jenkins controller image did not build; the running image is unchanged' >&2
    exit 1
  fi
  install -d -m 0755 "\$build_dir"
  install -m 0644 "\$new_build/Dockerfile" "\$new_build/plugins.txt" "\$build_dir/"
  echo 'PASS: Jenkins controller image rebuilt (Dockerfile or plugins changed)'
fi
rm -rf "\$new_build"

endpoint=\$(aws eks describe-cluster --region "\$REGION" --name "\$CLUSTER_NAME" --query 'cluster.endpoint' --output text)
certificate=\$(aws eks describe-cluster --region "\$REGION" --name "\$CLUSTER_NAME" --query 'cluster.certificateAuthority.data' --output text)
kubernetes_token=\$(aws ssm get-parameter --region "\$REGION" --name "\$KUBERNETES_PARAMETER" --with-decryption --query 'Parameter.Value' --output text)
terraform_kubernetes_token=\$(aws ssm get-parameter --region "\$REGION" --name "\$TERRAFORM_KUBERNETES_PARAMETER" --with-decryption --query 'Parameter.Value' --output text)
release_kubernetes_token=\$(aws ssm get-parameter --region "\$REGION" --name "\$RELEASE_KUBERNETES_PARAMETER" --with-decryption --query 'Parameter.Value' --output text)
gitlab_checkout_token=\$(aws ssm get-parameter --region "\$REGION" --name "\$GITLAB_CHECKOUT_PARAMETER" --with-decryption --query 'Parameter.Value' --output text)
gitlab_push_token=\$(aws ssm get-parameter --region "\$REGION" --name "\$GITLAB_PUSH_PARAMETER" --with-decryption --query 'Parameter.Value' --output text)
webhook_secret=\$(aws ssm get-parameter --region "\$REGION" --name "\$WEBHOOK_PARAMETER" --with-decryption --query 'Parameter.Value' --output text)
slack_token=\$(aws ssm get-parameter --region "\$REGION" --name "\$SLACK_PARAMETER" --with-decryption --query 'Parameter.Value' --output text)

[[ -n "\$endpoint" ]]
[[ -n "\$kubernetes_token" ]]
[[ -n "\$terraform_kubernetes_token" ]]
[[ -n "\$release_kubernetes_token" ]]
[[ -n "\$gitlab_checkout_token" ]]
[[ -n "\$gitlab_push_token" ]]
[[ -n "\$webhook_secret" ]]
[[ -n "\$slack_token" ]]

echo 'PASS: current EKS and GitLab credentials resolved'

umask 077
printf '%s' "\$certificate" | base64 --decode > /srv/jenkins/eks-ca.pem
cat > /srv/jenkins/eks.env <<ENVIRONMENT
KUBERNETES_URL=\$endpoint
KUBERNETES_TOKEN=\$kubernetes_token
KUBERNETES_TERRAFORM_TOKEN=\$terraform_kubernetes_token
KUBERNETES_RELEASE_TOKEN=\$release_kubernetes_token
JENKINS_PUBLIC_URL=https://jenkins.\$DOMAIN_NAME/
GITLAB_CHECKOUT_TOKEN=\$gitlab_checkout_token
GITLAB_PUSH_TOKEN=\$gitlab_push_token
GITLAB_WEBHOOK_SECRET=\$webhook_secret
SLACK_TOKEN=\$slack_token
ENVIRONMENT
chmod 0600 /srv/jenkins/eks.env /srv/jenkins/eks-ca.pem

echo 'PASS: Jenkins environment synchronized'

/usr/local/sbin/restart-amonsul-jenkins >/dev/null
started_at=\$(docker inspect -f '{{.State.StartedAt}}' jenkins)
# Up to 15 minutes: the first start after plugin upgrades migrates their data; the 4 minutes this
# waited before were not enough on 2026-11-08.
ready=false
for attempt in \$(seq 1 450); do
  if curl -fsS http://127.0.0.1:8080/login >/dev/null 2>&1; then
    ready=true
    break
  fi
  sleep 2
done
if [[ "\$ready" != true ]]; then
  echo 'ERROR: Jenkins did not answer /login within 15 minutes. Container, /login status, log since the restart:' >&2
  docker inspect -f 'state={{.State.Status}} restarts={{.RestartCount}} started={{.State.StartedAt}}' jenkins >&2 || true
  curl -sS -o /dev/null -w 'login HTTP %{http_code}\n' http://127.0.0.1:8080/login >&2 || true
  docker logs --since "\$started_at" jenkins 2>&1 | grep -E 'SEVERE|Exception|AMONSUL_|Failed Loading plugin' | cut -c1-300 | tail -40 >&2 || true
  docker logs --tail 40 jenkins 2>&1 | cut -c1-300 >&2 || true
  exit 1
fi
echo 'PASS: Jenkins responding'

# The Kubernetes cloud Jenkins uses (config.xml, from JCasC) has this endpoint and credential.
cloud_ready=false
for attempt in \$(seq 1 30); do
  if grep -Fq "<serverUrl>\$endpoint</serverUrl>" /srv/jenkins/home/config.xml &&
     grep -Fq '<credentialsId>eks-service-account</credentialsId>' /srv/jenkins/home/config.xml; then
    cloud_ready=true
    break
  fi
  sleep 2
done
[[ "\$cloud_ready" == true ]] || { echo 'ERROR: the Jenkins Kubernetes cloud did not converge to the current endpoint' >&2; exit 1; }
echo 'PASS: Jenkins Kubernetes cloud uses the current endpoint'

kubernetes_http=\$(docker exec jenkins sh -c 'curl -k -sS -o /dev/null -w "%{http_code}" -H "Authorization: Bearer \$KUBERNETES_TOKEN" "\$KUBERNETES_URL/api/v1/namespaces/ci/pods"')
echo "Kubernetes API HTTP: \$kubernetes_http"
[[ "\$kubernetes_http" == 200 ]]
release_http=\$(docker exec jenkins sh -c 'curl -k -sS -o /dev/null -w "%{http_code}" -H "Authorization: Bearer \$KUBERNETES_RELEASE_TOKEN" "\$KUBERNETES_URL/api/v1/namespaces/ci-release/pods"')
echo "Kubernetes API HTTP (release cloud): \$release_http"
[[ "\$release_http" == 200 ]]

# Project tokens have no API scope: check them over Git HTTPS. The checkout token must not write.
gitlab_repo="https://gitlab.\$DOMAIN_NAME/\$GITLAB_PROJECT.git"
# USER TOKEN SERVICE: HTTP status of the Git ref advertisement. The login goes to curl on stdin,
# so the token never appears in a process list.
git_http_status() {
  printf 'user = "%s:%s"\n' "\$1" "\$2" |
    curl -sS -o /dev/null -w '%{http_code}' -K - "\$gitlab_repo/info/refs?service=\$3"
}
checkout_read_http=\$(git_http_status jenkins-checkout "\$gitlab_checkout_token" git-upload-pack)
checkout_write_http=\$(git_http_status jenkins-checkout "\$gitlab_checkout_token" git-receive-pack)
push_write_http=\$(git_http_status oauth2 "\$gitlab_push_token" git-receive-pack)
echo "GitLab checkout token: read \$checkout_read_http, write \$checkout_write_http (expected 200 and not 200)"
echo "GitLab push token: write \$push_write_http (expected 200)"
[[ "\$checkout_read_http" == 200 && "\$checkout_write_http" != 200 && "\$push_write_http" == 200 ]]

slack_auth=\$(curl -sS -H "Authorization: Bearer \$slack_token" https://slack.com/api/auth.test | jq -r '.ok')
echo "Slack auth: \$slack_auth"
[[ "\$slack_auth" == true ]]

python3 <<'PY'
import sys
import xml.etree.ElementTree as ET

path = "/srv/jenkins/home/jobs/weather-app-pipeline/config.xml"
root = ET.parse(path).getroot()
for node in root.iter():
    if not node.tag.endswith("GitLabPushTrigger"):
        continue
    def value(name):
        item = node.find(name)
        return "" if item is None or item.text is None else item.text.strip()
    secret = node.find("secretToken")
    secret_ok = secret is not None and secret.text is not None and bool(secret.text.strip())
    print("TRIGGER_PRESENT=true")
    print("PUSH=" + value("triggerOnPush"))
    print("BRANCH_FILTER=" + value("branchFilterType"))
    print("INCLUDE=" + value("includeBranchesSpec"))
    print("SECRET_CONFIGURED=" + str(secret_ok).lower())
    if not (
        value("triggerOnPush") == "true"
        and value("triggerOnMergeRequest") == "false"
        and value("branchFilterType") == "NameBasedFilter"
        and value("includeBranchesSpec") == "production"
        and secret_ok
    ):
        sys.exit(2)
    break
else:
    print("TRIGGER_PRESENT=false")
    sys.exit(3)
PY

# Since this restart, not the last 5 minutes: a slow start puts the init scripts' lines further back.
for marker in 'AMONSUL_GITLAB_TRIGGER: configured weather-app-pipeline for production' \\
  'AMONSUL_TERRAFORM_PIPELINE: configured' 'AMONSUL_RELEASE_PIPELINE: configured'; do
  docker logs --since "\$started_at" jenkins 2>&1 | grep -F "\$marker" >/dev/null || {
    echo "ERROR: Jenkins did not log '\$marker' after the restart (init.groovy.d)." >&2
    false
  }
done
if docker logs --since "\$started_at" jenkins 2>&1 | grep -E 'Message: Unauthorized|401 Unauthorized' >/dev/null; then
  echo 'ERROR: Jenkins logged an authentication failure after restart.' >&2
  false
fi

unset kubernetes_token terraform_kubernetes_token release_kubernetes_token gitlab_checkout_token gitlab_push_token webhook_secret slack_token

# Plugins listed without a version: print what the build resolved, to pin in jenkins/plugins.txt.
for plugin in \$(grep -vE '^#|:' "\$build_dir/plugins.txt"); do
  version=\$(unzip -p "/srv/jenkins/home/plugins/\$plugin.jpi" META-INF/MANIFEST.MF 2>/dev/null |
    tr -d '\\r' | sed -n 's/^Plugin-Version: //p')
  echo "UNPINNED PLUGIN: \$plugin:\${version:-not installed}"
done

echo 'PASS: Jenkins runtime authentication and trigger verified'
EOF
)

encoded_script=$(printf '%s' "$remote_script" | base64 -w0)
remote_command="printf '%s' '$encoded_script' | base64 --decode | sudo /bin/bash"
parameters=$(jq -nc --arg command "$remote_command" '{commands:[$command]}')
command_id=$(aws ssm send-command --region "$region" --instance-ids "$jenkins_instance" --document-name AWS-RunShellScript --parameters "$parameters" --query 'Command.CommandId' --output text)
status=Pending
# Up to 30 minutes: a controller image rebuild downloads every plugin, then the start waits up to 15.
progress_detail "Jenkins configuration (SSM command $command_id)"
for attempt in $(seq 1 360); do
  status=$(aws ssm get-command-invocation --region "$region" --command-id "$command_id" --instance-id "$jenkins_instance" --query 'Status' --output text 2>/dev/null || echo Pending)
  case $status in Pending|InProgress|Delayed) ;; *) break ;; esac
  if (( attempt % 6 == 0 )); then
    # 503 while Jenkins starts, 200 once it is up, 502/504 while the container is not there.
    login=$(curl -sS -o /dev/null -m 5 -w '%{http_code}' "https://jenkins.$domain_name/login" 2>/dev/null || true)
    progress_note "Jenkins: SSM command $status; https://jenkins.$domain_name/login answers ${login:-nothing}"
  fi
  sleep 5
done
# The PASS lines always; the remote stderr only if the step failed.
output=$(aws ssm get-command-invocation --region "$region" --command-id "$command_id" --instance-id "$jenkins_instance" --query '[StandardOutputContent,StandardErrorContent]' --output json)
jq -r '.[0]' <<<"$output"
[[ "$status" == Success ]] || {
  jq -r '.[1]' <<<"$output" >&2
  echo "ERROR: the Jenkins configuration on $jenkins_instance ended with status $status (SSM command $command_id)" >&2
  exit 1
}
