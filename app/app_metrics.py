"""Prometheus instrumentation for the weather application."""

import os
import threading
import time

import flask
from prometheus_client import CONTENT_TYPE_LATEST
from prometheus_client import Counter
from prometheus_client import Histogram
from prometheus_client import generate_latest

import app_event_logging


HTTP_REQUESTS = Counter(
    "weather_http_requests_total",
    "Weather application HTTP responses.",
    ("method", "endpoint", "status"),
)

HTTP_REQUEST_DURATION = Histogram(
    "weather_http_request_duration_seconds",
    "Weather application HTTP request duration in seconds.",
    ("method", "endpoint"),
    buckets=(0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5, 10),
)

CITY_LOOKUPS = Counter(
    "weather_city_lookups_total",
    "Number of forecast lookups for each validated city and country.",
    ("city", "country"),
)

MAX_CITY_LABELS = int(os.environ.get("MAX_CITY_METRIC_LABELS", "250"))
_CITY_LABELS = set()
_CITY_LABELS_LOCK = threading.Lock()


def _bounded_city_labels(city, country):
    """Return normalized city labels while enforcing a finite series budget."""
    pair = (str(city).strip()[:80], str(country).strip()[:80])

    with _CITY_LABELS_LOCK:
        if pair in _CITY_LABELS:
            return pair
        if len(_CITY_LABELS) >= MAX_CITY_LABELS:
            return "__other__", "__other__"
        _CITY_LABELS.add(pair)
        return pair


def _endpoint_label():
    """Return a bounded-cardinality endpoint label for the current request."""
    if flask.request.url_rule is None:
        return "unmatched"
    return flask.request.url_rule.rule


def configure_metrics(flask_app):
    """Register request instrumentation and the Prometheus scrape endpoint."""

    @flask_app.before_request
    def start_request_timer():
        flask.g.prometheus_request_started = time.perf_counter()

    @flask_app.after_request
    def observe_request(response):
        if app_event_logging.should_exclude_request(
            flask.request.path,
            flask.request.user_agent.string,
        ):
            return response

        endpoint = _endpoint_label()
        method = flask.request.method
        started = getattr(flask.g, "prometheus_request_started", None)

        HTTP_REQUESTS.labels(
            method=method,
            endpoint=endpoint,
            status=str(response.status_code),
        ).inc()

        if started is not None:
            HTTP_REQUEST_DURATION.labels(
                method=method,
                endpoint=endpoint,
            ).observe(time.perf_counter() - started)

        return response

    @flask_app.get("/metrics")
    def prometheus_metrics():
        return flask.Response(
            generate_latest(),
            content_type=CONTENT_TYPE_LATEST,
        )


def record_city_lookup(city, country):
    """Increment the validated per-city forecast lookup counter."""
    city_label, country_label = _bounded_city_labels(city, country)
    CITY_LOOKUPS.labels(city=city_label, country=country_label).inc()
