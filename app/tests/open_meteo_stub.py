"""Local Open-Meteo stub for the pipeline smoke test, so releases do not call the live API.

/v1/search knows only London, United Kingdom; any other name has no results.
/v1/forecast returns seven days of fixed data starting today.
"""

import argparse
import datetime
import json
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

LONDON = {
    "name": "London",
    "country": "United Kingdom",
    "latitude": 51.50853,
    "longitude": -0.12574,
    "timezone": "Europe/London",
    "feature_code": "PPLC",
}


def forecast(days=7):
    """Return forecast JSON in Open-Meteo's shape."""
    start = datetime.date.today()
    dates = [(start + datetime.timedelta(days=offset)).isoformat() for offset in range(days)]
    hourly_times = [f"{date}T{hour:02d}:00" for date in dates for hour in range(24)]
    return {
        "daily": {
            "time": dates,
            "temperature_2m_max": [20.0] * days,
            "temperature_2m_min": [12.0] * days,
            "weather_code": [0] * days,
        },
        "hourly": {
            "time": hourly_times,
            "temperature_2m": [15.0] * len(hourly_times),
            "relative_humidity_2m": [70] * len(hourly_times),
        },
    }


class StubHandler(BaseHTTPRequestHandler):
    """Answer the geocoding and forecast requests the app makes."""

    def do_GET(self):  # pylint: disable=invalid-name
        """Return the fixture for the requested endpoint."""
        url = urlparse(self.path)
        params = parse_qs(url.query)
        if url.path == "/v1/search":
            name = params.get("name", [""])[0].strip().lower()
            body = {"results": [LONDON]} if name == "london" else {}
        elif url.path == "/v1/forecast":
            body = forecast()
        else:
            self.send_error(404)
            return
        payload = json.dumps(body).encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)


def main():
    """Serve the stub on 127.0.0.1 until killed."""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8099)
    args = parser.parse_args()
    ThreadingHTTPServer(("127.0.0.1", args.port), StubHandler).serve_forever()


if __name__ == "__main__":
    main()
