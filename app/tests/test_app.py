"""Tests for app.py"""

from unittest.mock import patch
import pytest
from prometheus_client import REGISTRY

from app import app
import app_metrics
import weather_errors


@pytest.fixture
def client():
    """Create a Flask test client."""
    app.config["TESTING"] = True

    with app.test_client() as test_client:
        yield test_client


def test_home_page_loads(client):
    """Tests that the home page loads."""
    response = client.get("/")

    assert response.status_code == 200


@pytest.mark.parametrize(
    ("path", "expected_status"),
    [("/healthz", 200), ("/readyz", 200)],
)
def test_health_endpoints_are_quiet(client, path, expected_status):
    """Kubernetes probes succeed without producing external log events."""
    with patch("app.app_event_logging.emit_weather_log") as emit_log:
        response = client.get(path)

    assert response.status_code == expected_status
    emit_log.assert_not_called()


def test_home_page_emits_structured_request_log(client):
    """Tests that an application request produces a structured log event."""
    with patch("app.app_event_logging.emit_weather_log") as emit_log:
        response = client.get(
            "/",
            headers={"X-Exercise-Trace-Id": "exercise-123"},
        )

    assert response.status_code == 200
    event = emit_log.call_args.args[0]
    assert event["event"] == "http_request"
    assert event["method"] == "GET"
    assert event["path"] == "/"
    assert event["status_code"] == 200
    assert event["trace_id"] == "exercise-123"
    assert event["duration_ms"] >= 0


def test_user_controlled_log_fields_are_bounded(client):
    """A caller cannot create oversized structured log fields."""
    with patch("app.app_event_logging.emit_weather_log") as emit_log:
        response = client.get(
            "/",
            headers={"X-Exercise-Trace-Id": "x" * 500},
        )

    assert response.status_code == 200
    event_length = len(emit_log.call_args.args[0]["trace_id"])
    assert event_length == 120


def test_metrics_endpoint_does_not_emit_application_event(client):
    """Tests that Prometheus scrapes do not pollute application event logs."""
    with patch("app.app_event_logging.emit_weather_log") as emit_log:
        response = client.get("/metrics")

    assert response.status_code == 200
    emit_log.assert_not_called()


def test_alb_health_check_does_not_emit_application_event(client):
    """Tests that recurring ALB health checks stay out of application logs."""
    metric_labels = {
        "method": "GET",
        "endpoint": "/",
        "status": "200",
    }
    before = REGISTRY.get_sample_value(
        "weather_http_requests_total",
        metric_labels,
    ) or 0

    with patch("app.app_event_logging.emit_weather_log") as emit_log:
        response = client.get(
            "/",
            headers={"User-Agent": "ELB-HealthChecker/2.0"},
        )

    assert response.status_code == 200
    emit_log.assert_not_called()
    after = REGISTRY.get_sample_value(
        "weather_http_requests_total",
        metric_labels,
    ) or 0
    assert after == before


def test_metrics_endpoint_exposes_python_and_http_metrics(client):
    """Tests that Prometheus receives default and application HTTP metrics."""
    client.get("/")
    response = client.get("/metrics")

    assert response.status_code == 200
    assert response.content_type.startswith("text/plain")
    assert b"python_info" in response.data
    assert b"process_cpu_seconds_total" in response.data
    assert b"weather_http_requests_total" in response.data


def test_forecast_empty_search(client):
    """Tests that an empty search shows an error."""
    response = client.get("/forecast?search=")

    assert response.status_code == 400
    assert b"Please enter a city name." in response.data


def test_weather_error_emits_parsed_error_fields(client):
    """Tests that handled application errors are represented in the log."""
    with patch("app.app_event_logging.emit_weather_log") as emit_log:
        response = client.get("/forecast?search=")

    assert response.status_code == 400
    event = emit_log.call_args.args[0]
    assert event["event"] == "application_error"
    assert event["level"] == "WARNING"
    assert event["error_type"] == "EmptyCityError"
    assert event["search"] == ""


def test_forecast_empty_city_before_comma(client):
    """Tests that missing city before comma shows an error."""
    response = client.get("/forecast?search=,Israel")

    assert response.status_code == 400
    assert b"Please enter a city name." in response.data


def test_forecast_empty_country_after_comma(client):
    """Tests that missing country after comma shows an error."""
    response = client.get("/forecast?search=Tel Aviv,")

    assert response.status_code == 400
    assert b"Please enter a country after the comma." in response.data


def test_forecast_no_locations_found(client):
    """Tests that no matching locations show an error."""
    with patch("app.weather_service.get_locations", return_value=[]):
        response = client.get("/forecast?search=UnknownCity")

    assert response.status_code == 404
    assert b"Location not found. Please try again." in response.data


def test_forecast_multiple_locations(client):
    """Tests that multiple locations render the choose location page."""
    fake_locations = [
        {
            "name": "London",
            "country": "United Kingdom",
            "latitude": 51.5,
            "longitude": -0.1,
            "timezone": "Europe/London",
        },
        {
            "name": "London",
            "country": "Canada",
            "latitude": 42.9,
            "longitude": -81.2,
            "timezone": "America/Toronto",
        },
    ]

    with patch("app.weather_service.get_locations", return_value=fake_locations):
        response = client.get("/forecast?search=London")

    assert response.status_code == 200
    assert b"United Kingdom" in response.data
    assert b"Canada" in response.data


def test_forecast_single_location_redirects(client):
    """Tests that one exact location redirects to forecast/location."""
    fake_locations = [
        {
            "name": "London",
            "country": "United Kingdom",
            "latitude": 51.5,
            "longitude": -0.1,
            "timezone": "Europe/London",
        }
    ]

    with patch("app.weather_service.get_locations", return_value=fake_locations):
        response = client.get("/forecast?search=London")

    assert response.status_code == 302
    assert "/forecast/location" in response.location


def test_forecast_location_valid(client):
    """Tests that forecast/location renders forecast data."""
    metric_labels = {
        "city": "London",
        "country": "United Kingdom",
    }
    before = REGISTRY.get_sample_value(
        "weather_city_lookups_total",
        metric_labels,
    ) or 0
    fake_weather_data = {"fake": "weather data"}

    fake_weekly_forecast = [
        {
            "date": "2026-04-28",
            "day_temp": 20,
            "night_temp": 12,
            "condition": "Clear sky",
            "humidity": 70,
            "hourly": [
                {
                    "time": "00:00",
                    "temperature": 13,
                    "humidity": 60,
                }
            ],
        }
    ]

    with patch("app.weather_service.get_weather", return_value=fake_weather_data), \
         patch(
             "app.weather_service.build_weekly_forecast",
             return_value=fake_weekly_forecast
         ):

        response = client.get(
            "/forecast/location"
            "?name=London"
            "&country=United Kingdom"
            "&latitude=51.5"
            "&longitude=-0.1"
            "&timezone=Europe/London"
        )

    assert response.status_code == 200
    assert b"London" in response.data
    assert b"United Kingdom" in response.data
    assert b"Clear sky" in response.data
    after = REGISTRY.get_sample_value(
        "weather_city_lookups_total",
        metric_labels,
    )
    assert after == before + 1


def test_forecast_location_missing_parameter(client):
    """Tests that missing location parameters show an error."""
    response = client.get(
        "/forecast/location"
        "?name=London"
        "&country=United Kingdom"
        "&latitude=51.5"
        "&longitude=-0.1"
    )

    assert response.status_code == 400
    assert b"Please choose a valid location." in response.data


def test_forecast_location_invalid_coordinates(client):
    """Tests that invalid coordinates show an error."""
    response = client.get(
        "/forecast/location"
        "?name=London"
        "&country=United Kingdom"
        "&latitude=abc"
        "&longitude=-0.1"
        "&timezone=Europe/London"
    )

    assert response.status_code == 400
    assert b"Please choose a valid location." in response.data


def test_forecast_weather_service_error(client):
    """Tests that weather service errors are handled."""
    with patch(
        "app.weather_service.get_locations",
        side_effect=weather_errors.WeatherServiceError()
    ):
        response = client.get("/forecast?search=London")

    assert response.status_code == 503
    assert (
        b"Weather service is currently unavailable. Please try again later."
        in response.data
    )


def test_forecast_location_rejects_out_of_range_coordinates(client):
    """Coordinates outside the valid geographic ranges are rejected."""
    response = client.get(
        "/forecast/location"
        "?name=London"
        "&country=United Kingdom"
        "&latitude=91"
        "&longitude=-0.1"
        "&timezone=Europe/London"
    )

    assert response.status_code == 400
    assert b"Please choose a valid location." in response.data


def test_city_metric_uses_overflow_labels_after_budget_is_full():
    """Untrusted city input cannot create an unbounded number of time series."""
    with app_metrics._CITY_LABELS_LOCK:  # pylint: disable=protected-access
        original_labels = set(app_metrics._CITY_LABELS)  # pylint: disable=protected-access
        app_metrics._CITY_LABELS.clear()  # pylint: disable=protected-access

    try:
        with patch.object(app_metrics, "MAX_CITY_LABELS", 1):
            assert app_metrics._bounded_city_labels("London", "UK") == (  # pylint: disable=protected-access
                "London",
                "UK",
            )
            assert app_metrics._bounded_city_labels("Paris", "France") == (  # pylint: disable=protected-access
                "__other__",
                "__other__",
            )
    finally:
        with app_metrics._CITY_LABELS_LOCK:  # pylint: disable=protected-access
            app_metrics._CITY_LABELS.clear()  # pylint: disable=protected-access
            app_metrics._CITY_LABELS.update(original_labels)  # pylint: disable=protected-access
