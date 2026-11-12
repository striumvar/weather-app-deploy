"""Environment expiry (IDP). Deletes environments/<name>.yaml from the environments repository once its
`expires` date (UTC) has passed; the ApplicationSet then removes the environment. Then deletes env-*
namespaces whose Application is gone (Argo CD removes an Application's resources, not the namespace
CreateNamespace made). DRY_RUN=true only reports."""
import datetime
import json
import os
import re
import ssl
import sys
import urllib.error
import urllib.parse
import urllib.request

GITLAB = os.environ.get("GITLAB_URL", "https://gitlab.amonsul.org")
PROJECT = os.environ.get("ENVIRONMENTS_PROJECT", "mark.etlis/environments")
BRANCH = os.environ.get("ENVIRONMENTS_BRANCH", "main")
KUBE = os.environ.get("KUBE_API", "https://kubernetes.default.svc")
SA = os.environ.get("SA_DIR", "/var/run/secrets/kubernetes.io/serviceaccount")
DRY_RUN = os.environ.get("DRY_RUN") == "true"
EXPIRES = re.compile(r"^expires:\s*[\"']?(\d{4}-\d{2}-\d{2})", re.M)


def gitlab(method, path, body=None, raw=False):
    request = urllib.request.Request(
        f"{GITLAB}/api/v4{path}", method=method,
        data=None if body is None else json.dumps(body).encode(),
        headers={"PRIVATE-TOKEN": os.environ["GITLAB_TOKEN"], "Content-Type": "application/json"})
    with urllib.request.urlopen(request, timeout=30) as response:
        data = response.read()
    if raw:
        return data.decode()
    return json.loads(data) if data else None


def kube(method, path):
    token = open(f"{SA}/token", encoding="utf-8").read().strip()
    context = ssl.create_default_context(cafile=f"{SA}/ca.crt")
    request = urllib.request.Request(f"{KUBE}{path}", method=method, headers={"Authorization": f"Bearer {token}"})
    with urllib.request.urlopen(request, timeout=30, context=context) as response:
        return json.loads(response.read())


def expired(today):
    project = urllib.parse.quote(PROJECT, safe="")
    try:
        tree = gitlab("GET", f"/projects/{project}/repository/tree?path=environments&ref={BRANCH}&per_page=100")
    except urllib.error.HTTPError as error:
        if error.code == 404:
            return []
        raise
    found = []
    for item in tree:
        if item["type"] != "blob" or not item["name"].endswith(".yaml"):
            continue
        path = urllib.parse.quote(item["path"], safe="")
        text = gitlab("GET", f"/projects/{project}/repository/files/{path}/raw?ref={BRANCH}", raw=True)
        match = EXPIRES.search(text)
        if not match:
            print(f"WARNING: {item['path']} has no expires date; left alone")
            continue
        if datetime.date.fromisoformat(match[1]) < today:
            found.append((item["path"], match[1]))
    return found


def remove_files(files):
    project = urllib.parse.quote(PROJECT, safe="")
    for path, date in files:
        print(f"{path} expired on {date}: deleting" + (" (dry run)" if DRY_RUN else ""))
        if not DRY_RUN:
            gitlab("POST", f"/projects/{project}/repository/commits", {
                "branch": BRANCH,
                "commit_message": f"Remove expired environment {os.path.basename(path)[:-5]} (expired {date})",
                "actions": [{"action": "delete", "file_path": path}],
            })


def remove_orphan_namespaces(now):
    selector = urllib.parse.quote("amonsul.org/environment")
    apps = kube("GET", f"/apis/argoproj.io/v1alpha1/namespaces/argocd/applications?labelSelector={selector}")
    wanted = {app["spec"]["destination"]["namespace"] for app in apps["items"]}
    namespaces = kube("GET", f"/api/v1/namespaces?labelSelector={selector}")
    for namespace in namespaces["items"]:
        name = namespace["metadata"]["name"]
        created = datetime.datetime.fromisoformat(namespace["metadata"]["creationTimestamp"].replace("Z", "+00:00"))
        if (not name.startswith("env-") or name in wanted or namespace["status"].get("phase") != "Active"
                or now - created < datetime.timedelta(minutes=15)):
            continue
        print(f"namespace {name} has no Application: deleting" + (" (dry run)" if DRY_RUN else ""))
        if not DRY_RUN:
            kube("DELETE", f"/api/v1/namespaces/{name}")


def main():
    now = datetime.datetime.now(datetime.timezone.utc)
    files = expired(now.date())
    remove_files(files)
    remove_orphan_namespaces(now)
    print(f"expiry check done: {len(files)} expired")


if __name__ == "__main__":
    sys.exit(main())
