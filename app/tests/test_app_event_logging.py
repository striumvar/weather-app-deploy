"""Tests for bounded structured application logging."""

import json

import app_event_logging


def test_probe_and_metrics_requests_are_excluded():
    """Recurring automated traffic must not pollute requested dev logs."""
    for path in ("/metrics", "/healthz", "/readyz"):
        assert app_event_logging.should_exclude_request(path, "pytest")
    assert app_event_logging.should_exclude_request("/", "ELB-HealthChecker/2.0")
    assert not app_event_logging.should_exclude_request("/", "pytest")


def test_emit_weather_log_writes_one_local_json_object(capsys):
    """Each event is a compact structured stdout record with runtime metadata."""
    app_event_logging.emit_weather_log({"event": "test", "trace_id": "unit"})

    payload = json.loads(capsys.readouterr().out)
    assert payload["application"] == "weather-app"
    assert payload["event"] == "test"
    assert payload["trace_id"] == "unit"
