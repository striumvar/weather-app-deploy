"""Environment status (IDP): Prometheus metrics for every environment, scraped by Alloy
(prometheus.io/scrape) into Mimir; Grafana shows them (dashboard environments) and alerts on them.
Per environment: Argo CD sync and health, the Rollout's phase and ready pods, /healthz through the real
ALB (as a user reaches it), and the time left before it expires. Collected at most every 30 seconds."""
import datetime
import json
import os
import ssl
import time
import urllib.error
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

DOMAIN = os.environ.get("DOMAIN", "amonsul.org")
KUBE = os.environ.get("KUBE_API", "https://kubernetes.default.svc")
SA = os.environ.get("SA_DIR", "/var/run/secrets/kubernetes.io/serviceaccount")
PORT = int(os.environ.get("PORT", "9101"))
CACHE_SECONDS = 30
_cache = {"at": 0.0, "text": ""}


def kube(path):
    token = open(f"{SA}/token", encoding="utf-8").read().strip()
    context = ssl.create_default_context(cafile=f"{SA}/ca.crt")
    request = urllib.request.Request(f"{KUBE}{path}", headers={"Authorization": f"Bearer {token}"})
    with urllib.request.urlopen(request, timeout=15, context=context) as response:
        return json.loads(response.read())


def probe(url):
    start = time.monotonic()
    try:
        with urllib.request.urlopen(url, timeout=5) as response:
            return (1 if response.status == 200 else 0), time.monotonic() - start
    except (urllib.error.URLError, OSError):
        return 0, time.monotonic() - start


def label(value):
    return str(value).replace("\\", "\\\\").replace('"', '\\"').replace("\n", " ")


def collect():
    now = datetime.datetime.now(datetime.timezone.utc)
    selector = urllib.parse.quote("amonsul.org/environment")
    apps = kube(f"/apis/argoproj.io/v1alpha1/namespaces/argocd/applications?labelSelector={selector}")["items"]
    out = [
        "# HELP amonsul_environments Number of environments (files in the environments repository).",
        "# TYPE amonsul_environments gauge",
        f"amonsul_environments {len(apps)}",
    ]
    series = {name: [] for name in ("info", "synced", "healthy", "rollout_healthy", "ready_pods",
                                    "http_up", "http_seconds", "expiry_seconds")}
    for app in apps:
        env = app["metadata"]["labels"]["amonsul.org/environment"]
        annotations = app["metadata"].get("annotations", {})
        status = app.get("status", {})
        image = (app["spec"].get("source", {}).get("helm", {}).get("valuesObject") or {}).get("image", {}).get("tag", "")
        tag = f'environment="{label(env)}"'
        series["info"].append(f'{{{tag},owner="{label(annotations.get("amonsul.org/owner", ""))}",image="{label(image)}"}} 1')
        series["synced"].append(f"{{{tag}}} {int(status.get('sync', {}).get('status') == 'Synced')}")
        series["healthy"].append(f"{{{tag}}} {int(status.get('health', {}).get('status') == 'Healthy')}")
        try:
            rollout = kube(f"/apis/argoproj.io/v1alpha1/namespaces/env-{env}/rollouts/weather-app")
            phase, ready = rollout.get("status", {}).get("phase"), rollout.get("status", {}).get("readyReplicas", 0)
        except urllib.error.HTTPError:
            phase, ready = None, 0
        series["rollout_healthy"].append(f"{{{tag}}} {int(phase == 'Healthy')}")
        series["ready_pods"].append(f"{{{tag}}} {ready or 0}")
        up, seconds = probe(f"https://env-{env}.{DOMAIN}/healthz")
        series["http_up"].append(f"{{{tag}}} {up}")
        series["http_seconds"].append(f"{{{tag}}} {seconds:.3f}")
        try:
            end = datetime.datetime.combine(datetime.date.fromisoformat(annotations.get("amonsul.org/expires", "")),
                                            datetime.time.max, datetime.timezone.utc)
            series["expiry_seconds"].append(f"{{{tag}}} {int((end - now).total_seconds())}")
        except ValueError:
            pass
    helps = {
        "info": "Environment owner and image tag.",
        "synced": "1 if Argo CD has synced the environment.",
        "healthy": "1 if Argo CD reports the environment Healthy.",
        "rollout_healthy": "1 if the environment's Rollout is Healthy.",
        "ready_pods": "Ready weather-app pods in the environment.",
        "http_up": "1 if https://env-<name>.<domain>/healthz answered 200 through the ALB.",
        "http_seconds": "Time /healthz took through the ALB.",
        "expiry_seconds": "Seconds until the environment expires (end of its expires date, UTC).",
    }
    for name, values in series.items():
        out += [f"# HELP amonsul_environment_{name} {helps[name]}", f"# TYPE amonsul_environment_{name} gauge"]
        out += [f"amonsul_environment_{name}{value}" for value in values]
    return "\n".join(out) + "\n"


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path not in ("/metrics", "/healthz"):
            self.send_error(404)
            return
        body = b"ok\n"
        if self.path == "/metrics":
            if time.time() - _cache["at"] > CACHE_SECONDS:
                try:
                    _cache["text"], _cache["at"] = collect(), time.time()
                except Exception as error:  # report the failure as a metric, keep serving
                    _cache["text"] = f"# collection failed: {error}\namonsul_environments_collect_errors 1\n"
            body = _cache["text"].encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/plain; version=0.0.4")
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    ThreadingHTTPServer(("", PORT), Handler).serve_forever()
