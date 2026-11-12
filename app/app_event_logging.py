"""Structured Weather App logging to the Kubernetes container log."""

import json
import os
from datetime import datetime, timezone


def should_exclude_request(path, user_agent):
    """Return whether an automated request should stay out of exercise logs."""
    return path in {"/metrics", "/healthz", "/readyz"} or user_agent.startswith(
        "ELB-HealthChecker/"
    )


def _utc_timestamp():
    """Return an ISO 8601 UTC timestamp."""
    return datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")


def emit_weather_log(fields):
    """Write one structured event to stdout for normal cluster log collection."""
    payload = {
        "application": "weather-app",
        "pod": os.environ.get("HOSTNAME", "unknown"),
        "release": os.environ.get("APP_VERSION", "unknown"),
        "timestamp": _utc_timestamp(),
        **fields,
    }
    print(json.dumps(payload, separators=(",", ":"), sort_keys=True), flush=True)
