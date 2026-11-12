#!/usr/bin/env bash
# Silences the Grafana alerts (folder "Alerts") while the platform is brought up or taken down, when
# the cluster is missing or half-built and every rule would fire:
#   scripts/monitoring-silence.sh start MINUTES REASON   silence for MINUTES (ends by itself)
#   scripts/monitoring-silence.sh end                    end every silence these commands started
# Runs on the monitoring host over SSM against Grafana's local API with a service-account token that
# stays on the host. amonsul up starts one after the monitoring stack is up and ends it when the
# bring-up verified; amonsul down starts one first.
#
# One-time setup (the token file and Grafana's data both live in /srv/monitoring, which up keeps):
#   1. Grafana > Administration > Users and access > Service accounts > Add service account:
#      name amonsul-silences, role Editor. Then Add service account token, no expiration; copy it.
#   2. aws ssm start-session --target <monitoring instance id>, then (not echoed, not in history):
#      sudo bash -c 'read -rs -p "Token: " t; echo; umask 077; printf "%s\n" "$t" > /srv/monitoring/grafana-silence-token; unset t'
set -Eeuo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=lib/tf.sh
source "$repo_root/scripts/lib/tf.sh"
region=${AWS_REGION:-${AWS_DEFAULT_REGION:-us-east-1}}
action=${1:-}
export AWS_PAGER=""
case $action in
  start) minutes=${2:?minutes}; reason=${3:?reason}; [[ $minutes =~ ^[0-9]+$ ]] || { echo "ERROR: minutes" >&2; exit 2; } ;;
  end) minutes=0; reason="" ;;
  *) sed -n '2,14p' "$0" >&2; exit 2 ;;
esac
[[ $reason =~ ^[A-Za-z0-9\ ._-]*$ ]] || { echo "ERROR: reason may hold letters, digits, space . _ - only" >&2; exit 2; }

monitoring_instance=$(tf "$repo_root/terraform/permanent" output -json service_instance_ids | jq -r '.monitoring')

remote_script="action='$action'
minutes='$minutes'
reason='$reason'
$(cat <<'REMOTE'
set -Eeuo pipefail
# Python, not jq: the monitoring host has no jq. The token is read from its file here.
ACTION=$action MINUTES=$minutes REASON=$reason python3 - <<'PY'
import datetime, json, os, sys, urllib.error, urllib.request

api = "http://127.0.0.1:3000/api/alertmanager/grafana/api/v2"
token_file = "/srv/monitoring/grafana-silence-token"
try:
    with open(token_file, encoding="utf-8") as f:
        token = f.read().strip()
except FileNotFoundError:
    token = ""
if not token:
    sys.exit(f"ERROR: {token_file} is missing or empty; see the setup in scripts/monitoring-silence.sh")

def grafana(method, path, body=None):
    request = urllib.request.Request(api + path, method=method, data=None if body is None else json.dumps(body).encode(),
                                     headers={"Authorization": "Bearer " + token, "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(request, timeout=10) as response:
            text = response.read()
    except urllib.error.HTTPError as error:
        if error.code in (401, 403):
            sys.exit(f"ERROR: Grafana refused the token in {token_file} (HTTP {error.code}): "
                     "revoked or expired, or the service account lacks the Editor role")
        raise
    return json.loads(text) if text else None

if os.environ["ACTION"] == "start":
    now = datetime.datetime.now(datetime.timezone.utc)
    end = now + datetime.timedelta(minutes=int(os.environ["MINUTES"]))
    silence = grafana("POST", "/silences", {
        "matchers": [{"name": "grafana_folder", "value": "Alerts", "isRegex": False, "isEqual": True}],
        "startsAt": now.isoformat(), "endsAt": end.isoformat(),
        "createdBy": "amonsul", "comment": "amonsul: " + os.environ["REASON"]})
    print(f"PASS: alerts silenced for {os.environ['MINUTES']} minutes ({os.environ['REASON']}): {silence['silenceID']}")
else:
    for silence in grafana("GET", "/silences"):
        if silence.get("createdBy") == "amonsul" and silence["status"]["state"] != "expired":
            grafana("DELETE", "/silence/" + silence["id"])
            print("PASS: ended silence " + silence["id"])
PY
REMOTE
)"

encoded_script=$(printf '%s' "$remote_script" | base64 -w0)
remote_command="printf '%s' '$encoded_script' | base64 --decode | sudo /bin/bash"
parameters=$(jq -nc --arg command "$remote_command" '{commands:[$command]}')
command_id=$(aws ssm send-command --region "$region" --instance-ids "$monitoring_instance" \
  --document-name AWS-RunShellScript --parameters "$parameters" --query 'Command.CommandId' --output text)
status=Pending
for _ in $(seq 1 60); do
  status=$(aws ssm get-command-invocation --region "$region" --command-id "$command_id" \
    --instance-id "$monitoring_instance" --query 'Status' --output text 2>/dev/null || echo Pending)
  case $status in Pending|InProgress|Delayed) sleep 2 ;; *) break ;; esac
done
output=$(aws ssm get-command-invocation --region "$region" --command-id "$command_id" \
  --instance-id "$monitoring_instance" --query '[StandardOutputContent,StandardErrorContent]' --output json)
jq -r '.[0]' <<<"$output"
[[ "$status" == Success ]] || { jq -r '.[1]' <<<"$output" >&2; exit 1; }
