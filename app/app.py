"""Flask Weather App routes, validation, metrics, and structured logging."""

import time
import flask
import app_event_logging
import app_metrics
import weather_errors
import weather_service


app = flask.Flask(__name__)
app_metrics.configure_metrics(app)

MAX_LOG_FIELD_LENGTH = 120


def bounded_log_field(value):
    """Bound user-controlled fields before writing a structured log record."""
    return str(value or "")[:MAX_LOG_FIELD_LENGTH]


def record_application_error(error):
    """Attach an application error to the current request log."""
    flask.g.weather_error = {
        "error_message": bounded_log_field(error),
        "error_type": bounded_log_field(type(error).__name__),
    }


@app.before_request
def start_request_log():
    """Record the monotonic start time for request-duration logging."""
    flask.g.request_started_at = time.monotonic()


@app.after_request
def emit_request_log(response):
    """Emit one structured request event to the Kubernetes container log."""
    if app_event_logging.should_exclude_request(
        flask.request.path,
        flask.request.user_agent.string,
    ):
        return response

    started_at = getattr(flask.g, "request_started_at", time.monotonic())
    event = {
        "duration_ms": round((time.monotonic() - started_at) * 1000, 2),
        "event": "http_request",
        "level": "INFO",
        "method": flask.request.method,
        "path": flask.request.path,
        "status_code": response.status_code,
        "trace_id": bounded_log_field(
            flask.request.headers.get("X-Exercise-Trace-Id", "")
        ),
    }

    if flask.request.path == "/forecast":
        event["search"] = bounded_log_field(flask.request.args.get("search", ""))
    elif flask.request.path == "/forecast/location":
        event["city"] = bounded_log_field(flask.request.args.get("name", ""))
        event["country"] = bounded_log_field(flask.request.args.get("country", ""))

    weather_error = getattr(flask.g, "weather_error", None)
    if weather_error:
        event.update(weather_error)
        event["event"] = "application_error"
        event["level"] = "WARNING"

    app_event_logging.emit_weather_log(event)
    return response


def render_home_error(error):
    """Render the home page with an error message."""
    return flask.render_template(
        "home_page.html",
        error=str(error),
    )


def parse_location_search(search_text):
    """Split search text into city and optional country."""
    search_text = search_text.strip()

    if "," not in search_text:
        return search_text, "", False

    city, country = search_text.split(",", 1)
    return city.strip(), country.strip(), True


def get_location_from_request():
    """Build a location dictionary from forecast search parameters."""
    name = flask.request.args.get("name")
    country = flask.request.args.get("country")
    latitude = flask.request.args.get("latitude")
    longitude = flask.request.args.get("longitude")
    timezone = flask.request.args.get("timezone")

    if not name or not country or not latitude or not longitude or not timezone:
        return None

    try:
        latitude = float(latitude)
        longitude = float(longitude)
    except ValueError:
        return None

    if not -90 <= latitude <= 90 or not -180 <= longitude <= 180:
        return None
    if len(name) > 100 or len(country) > 100 or len(timezone) > 100:
        return None

    return {
        "name": name,
        "country": country,
        "latitude": latitude,
        "longitude": longitude,
        "timezone": timezone
    }


@app.errorhandler(weather_errors.WeatherAppError)
def handle_weather_app_error(error):
    """Handle app errors by showing the home page."""
    record_application_error(error)
    return render_home_error(error), error.status_code


@app.errorhandler(weather_service.WeatherDataError)
def handle_weather_data_error(_error):
    """Handle invalid weather API data by showing a data error."""
    error = weather_errors.InvalidWeatherDataError()
    record_application_error(error)
    return render_home_error(error), error.status_code


@app.route("/")
def home():
    """Render the home page."""
    return flask.render_template("home_page.html")


@app.get("/healthz")
def health_check():
    """Return a process liveness response without calling external services."""
    return {"status": "ok"}


@app.get("/readyz")
def readiness_check():
    """Return readiness once Flask can serve requests."""
    return {"status": "ready"}


@app.route("/forecast")
def search_forecast():
    """Handle a city search and route the user to the correct next page."""
    search_text = flask.request.args.get("search", "").strip()

    if not search_text:
        raise weather_errors.EmptyCityError()

    city, country, has_comma = parse_location_search(search_text)

    if not city:
        raise weather_errors.EmptyCityError()

    if has_comma and not country:
        raise weather_errors.EmptyCountryError()

    locations = weather_service.get_locations(city, country)

    if not locations:
        raise weather_errors.LocationNotFoundError()

    if len(locations) > 1:
        return flask.render_template("choose_location.html", locations=locations)

    location = locations[0]

    return flask.redirect(flask.url_for(
        "forecast_for_location",
        name=location["name"],
        country=location["country"],
        latitude=location["latitude"],
        longitude=location["longitude"],
        timezone=location["timezone"]
    ))


@app.route("/forecast/location")
def forecast_for_location():
    """Render the forecast page for one exact selected location."""
    location = get_location_from_request()

    if location is None:
        raise weather_errors.InvalidLocationError()

    app_metrics.record_city_lookup(location["name"], location["country"])
    weather_data = weather_service.get_weather(location)
    weekly_forecast = weather_service.build_weekly_forecast(weather_data)

    return flask.render_template(
        "forecast.html",
        city=location["name"],
        country=location["country"],
        weekly_forecast=weekly_forecast,
    )


if __name__ == "__main__":
    app.run(host="127.0.0.1", port=5000)
