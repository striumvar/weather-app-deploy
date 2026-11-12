"""Tests for weather_service.py"""

from unittest.mock import Mock, patch

import weather_service


def test_weather_code():
    """Tests if weather code returns correctly."""
    assert weather_service.weather_code_to_text(0) == "Clear sky"


def test_get_locations_filter_feature_code():
    """Tests that get_locations filters non-city results."""
    fake_response = Mock()
    fake_response.json.return_value = {
        "results": [
            {
                "name": "London",
                "country": "United Kingdom",
                "feature_code": "PPLC",
            },
            {
                "name": "London Airport",
                "country": "United Kingdom",
                "feature_code": "AIRP",
            },
        ]
    }

    with patch("weather_service.requests.get", return_value=fake_response):
        locations = weather_service.get_locations("London")

    assert len(locations) == 1
    assert locations[0]["name"] == "London"
    assert locations[0]["feature_code"] == "PPLC"


def test_get_locations_filter_country():
    """Test that get_locations filters results by country."""
    fake_response = Mock()
    fake_response.json.return_value = {
        "results": [
            {
                "name": "London",
                "country": "United Kingdom",
                "feature_code": "PPLC",
            },
            {
                "name": "London",
                "country": "Canada",
                "feature_code": "PPL",
            },
        ]
    }

    with patch("weather_service.requests.get", return_value=fake_response):
        locations = weather_service.get_locations("London", "Canada")

    assert len(locations) == 1
    assert locations[0]["country"] == "Canada"


def test_build_weekly_forecast_valid_data():
    """Test that build_weekly_forecast builds the expected weekly forecast."""
    weather_data = {
        "daily": {
            "time": ["2026-04-28"],
            "temperature_2m_max": [20],
            "temperature_2m_min": [12],
            "weather_code": [0],
        },
        "hourly": {
            "time": [
                "2026-04-28T00:00",
                "2026-04-28T01:00",
            ],
            "temperature_2m": [13, 14],
            "relative_humidity_2m": [60, 80],
        },
    }

    forecast = weather_service.build_weekly_forecast(weather_data)

    assert forecast == [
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
                },
                {
                    "time": "01:00",
                    "temperature": 14,
                    "humidity": 80,
                },
            ],
        }
    ]


def test_default_urls_are_live_open_meteo():
    """Production sets no override, so the defaults must be the live API."""
    assert weather_service.GEOCODING_URL == "https://geocoding-api.open-meteo.com/v1/search"
    assert weather_service.FORECAST_URL == "https://api.open-meteo.com/v1/forecast"
