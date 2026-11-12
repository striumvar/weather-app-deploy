"""Open-Meteo API access and forecast transformation."""

import os

import requests
from weather_errors import WeatherServiceError, InvalidWeatherDataError


class WeatherDataError(Exception):
    """Exception raised for missing or invalid weather API data."""


# Open-Meteo weather codes.
WEATHER_CODES = {
    0: "Clear sky",
    1: "Mainly clear",
    2: "Partly cloudy",
    3: "Overcast",
    45: "Fog",
    48: "Depositing rime fog",
    51: "Light drizzle",
    53: "Moderate drizzle",
    55: "Dense drizzle",
    61: "Slight rain",
    63: "Moderate rain",
    65: "Heavy rain",
    71: "Slight snow",
    73: "Moderate snow",
    75: "Heavy snow",
    80: "Slight rain showers",
    81: "Moderate rain showers",
    82: "Violent rain showers",
    95: "Thunderstorm",
}

# API feature that allows to filter search results to only cities.
CITY_FEATURE_CODES = {
    "PPL",
    "PPLA",
    "PPLA2",
    "PPLA3",
    "PPLA4",
    "PPLC",
}


# The pipeline smoke test points these at a local stub; production sets neither.
GEOCODING_URL = os.getenv(
    "OPEN_METEO_GEOCODING_URL", "https://geocoding-api.open-meteo.com/v1/search"
)
FORECAST_URL = os.getenv(
    "OPEN_METEO_FORECAST_URL", "https://api.open-meteo.com/v1/forecast"
)


def weather_code_to_text(code):
    """Convert an Open-Meteo weather code to readable text."""
    return WEATHER_CODES.get(code, "Unknown")


def get_locations(city, country=""):
    """Return a list of possible locations, based on city and/or country input."""
    url = GEOCODING_URL

    params = {
        "name": city,
        "count": 10,
        "language": "en",
        "format": "json"
    }
    try:
        response = requests.get(url, params=params, timeout=10)
        response.raise_for_status()
        data = response.json()

    except requests.RequestException as exc:
        raise WeatherServiceError() from exc

    except ValueError as exc:
        raise InvalidWeatherDataError() from exc

    locations = data.get("results", [])

    locations = [
        location for location in locations
        if location.get("feature_code") in CITY_FEATURE_CODES
    ]

    if country:
        country_lower = country.lower()

        locations = [
            location for location in locations
            if location.get("country", "").lower() == country_lower
        ]

    return locations


def get_weather(location):
    """Get forecast JSON for a location."""
    url = FORECAST_URL

    params = {
        "latitude": location["latitude"],
        "longitude": location["longitude"],
        "daily": "temperature_2m_max,temperature_2m_min,weather_code",
        "hourly": "temperature_2m,relative_humidity_2m",
        "timezone": location["timezone"],
        "forecast_days": 7
    }

    try:
        response = requests.get(url, params=params, timeout=10)
        response.raise_for_status()
        data = response.json()

    except requests.RequestException as exc:
        raise WeatherServiceError() from exc

    except ValueError as exc:
        raise InvalidWeatherDataError() from exc

    return data


def build_weekly_forecast(weather_data):
    """Build a weekly forecast list by parsing forecast JSON."""
    try:
        daily = weather_data["daily"]
        hourly_data = weather_data["hourly"]

        # One pass over the hours, grouped by date.
        hours_by_date = {}
        for time_text, temperature, humidity in zip(
            hourly_data["time"],
            hourly_data["temperature_2m"],
            hourly_data["relative_humidity_2m"],
            strict=True,
        ):
            date_part, time_part = time_text.split("T", 1)
            hours_by_date.setdefault(date_part, []).append({
                "time": time_part,
                "temperature": temperature,
                "humidity": humidity
            })

        weekly_forecast = []
        for date, day_temp, night_temp, code in zip(
            daily["time"],
            daily["temperature_2m_max"],
            daily["temperature_2m_min"],
            daily["weather_code"],
            strict=True,
        ):
            hourly = hours_by_date.get(date, [])
            if not hourly:
                raise WeatherDataError("Missing hourly humidity data.")
            weekly_forecast.append({
                "date": date,
                "day_temp": day_temp,
                "night_temp": night_temp,
                "condition": weather_code_to_text(code),
                "humidity": round(sum(hour["humidity"] for hour in hourly) / len(hourly)),
                "hourly": hourly
            })

        return weekly_forecast

    except (KeyError, TypeError, IndexError, ValueError):
        raise WeatherDataError("Invalid weather data.") from None
