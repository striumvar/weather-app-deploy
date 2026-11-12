#!/usr/bin/env python3
"""Stand-in for kubectl in the GitOps push tests: Argo CD and the Rollout as seen by wait-for-argocd.sh.

The cluster state follows the test's origin repository, the way Argo CD follows Git: the Application
reports origin's production commit, and the Rollout runs the image tag in that commit's
values-production.yaml. The scenario file (FAKE_KUBECTL_SCENARIO) changes that picture:

  origin          path of the bare origin repository (required)
  bad_tags        image tags whose Rollout ends Degraded (the smoke analysis failed)
  sync_failed     tags for which the Argo CD sync operation itself fails
  stale_revision  report this commit instead of origin's (Argo CD has not caught up)
  replicas, pods  the Rollout's replica count and the node of each ready stable pod (default 4: a a b b)
  land_on_first_call
                  on the first call, push one more commit to production (another change landing
                  after ours) before answering; Argo CD then reports that newer commit
"""

import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

VALUES = "gitops/charts/weather-app/values-production.yaml"
# Application -> (branch it tracks, release-state file), as in gitops/applications/.
BRANCHES = {
    "weather-app": ("production", VALUES),
}


def git(*args, cwd=None):
    return subprocess.run(["git", *args], cwd=cwd, check=True, capture_output=True, text=True).stdout


def land_commit(origin):
    """Push an unrelated commit to production, as a merge by someone else would."""
    with tempfile.TemporaryDirectory() as work:
        git("clone", "--quiet", "--branch", "production", origin, work)
        Path(work, "LANDED.txt").write_text("another change\n", encoding="utf-8")
        git("add", "LANDED.txt", cwd=work)
        git("-c", "user.name=Other", "-c", "user.email=other@example.org",
            "commit", "--quiet", "-m", "Another change on production", cwd=work)
        git("push", "--quiet", "origin", "HEAD:production", cwd=work)


def world(scenario, application):
    origin = scenario["origin"]
    state_file = Path(origin, "fake-kubectl-calls")
    first_call = not state_file.exists()
    state_file.write_text("called\n", encoding="utf-8")
    if first_call and scenario.get("land_on_first_call"):
        land_commit(origin)

    branch, values_file = BRANCHES[application]
    revision = scenario.get("stale_revision") or git("rev-parse", branch, cwd=origin).strip()
    values = git("show", f"{revision}:{values_file}", cwd=origin)
    tag = re.search(r'tag:\s*"([^"]+)"', values).group(1)
    pod_hash = hashlib.sha256(tag.encode()).hexdigest()[:10]

    degraded = tag in scenario.get("bad_tags", [])
    failed = tag in scenario.get("sync_failed", [])
    return {
        "application": {
            ".status.sync.revision": revision,
            ".status.sync.status": "Synced" if not failed else "OutOfSync",
            ".status.health.status": "Degraded" if degraded else "Healthy",
            ".status.operationState.phase": "Failed" if failed else "Succeeded",
            ".status.operationState.syncResult.revision": revision,
            "conditions": "SyncError: one or more objects failed to apply\n" if failed else "",
        },
        "rollout": {
            ".metadata.generation": "3",
            ".status.observedGeneration": "3",
            ".status.phase": "Degraded" if degraded else "Healthy",
            ".status.message": "RolloutAborted: metric \"healthz\" assessed Failed" if degraded else "",
            ".status.stableRS": "previous" if degraded else pod_hash,
            ".status.currentPodHash": pod_hash,
            ".spec.replicas": str(scenario.get("replicas", 4)),
        },
        "service_hash": "previous" if degraded else pod_hash,
        "pod_hash": pod_hash,
        "pods": scenario.get("pods", ["node-a", "node-a", "node-b", "node-b"]),
    }


def render(jsonpath, fields):
    """Fills a jsonpath template of {.field} lookups and {"literal"} strings, as kubectl does."""
    return "".join(json.loads(part) if part.startswith('"') else fields[part]
                   for part in re.findall(r"\{(.*?)\}", jsonpath))


def main(argv):
    scenario = json.loads(Path(os.environ["FAKE_KUBECTL_SCENARIO"]).read_text(encoding="utf-8"))
    with open(Path(scenario["origin"], "fake-kubectl.log"), "a", encoding="utf-8") as log:
        log.write(" ".join(argv) + "\n")
    if not argv or argv[0] != "get":
        sys.exit(f"fake kubectl: unsupported command {argv}")

    jsonpath = next((a.split("=", 1)[1] for a in argv if a.startswith("jsonpath=")), None)
    if jsonpath is None and "-o" in argv:
        value = argv[argv.index("-o") + 1]
        jsonpath = value[len("jsonpath="):] if value.startswith("jsonpath=") else None
    kind = argv[1]
    application = argv[2] if kind == "application" else "weather-app"
    state = world(scenario, application)

    if kind == "application":
        if jsonpath.startswith("{range .status.conditions"):
            print(state["application"]["conditions"], end="")
            return
        print(render(jsonpath, state["application"]), end="")
    elif kind == "rollout":
        print(render(jsonpath, state["rollout"]), end="")
    elif kind == "service":
        print(state["service_hash"], end="")
    elif kind == "pods":
        selector = argv[argv.index("-l") + 1]
        if selector == f"rollouts-pod-template-hash={state['pod_hash']}":
            print("".join(f"{node} True\n" for node in state["pods"]), end="")
    else:
        sys.exit(f"fake kubectl: unsupported kind {kind}")


if __name__ == "__main__":
    main(sys.argv[1:])
