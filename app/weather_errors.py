"""User-facing Weather App exception types and their HTTP status codes."""


class WeatherAppError(Exception):
    """Base class for weather app errors."""
    message = "Weather app error."
    status_code = 400

    def __str__(self):
        return self.message


class EmptyCityError(WeatherAppError):
    """Raised when the user did not enter a city."""
    message = "Please enter a city name."


class EmptyCountryError(WeatherAppError):
    """Raised when the user wrote a comma but no country."""
    message = "Please enter a country after the comma."


class LocationNotFoundError(WeatherAppError):
    """Raised when no matching location was found."""
    message = "Location not found. Please try again."
    status_code = 404


class InvalidLocationError(WeatherAppError):
    """Raised when selected location data is missing or invalid."""
    message = "Please choose a valid location."


class WeatherServiceError(WeatherAppError):
    """Raised when the weather service request fails."""
    message = "Weather service is currently unavailable. Please try again later."
    status_code = 503


class InvalidWeatherDataError(WeatherAppError):
    """Raised when the weather service returns invalid data."""
    message = "Invalid weather data. Please try again later."
    status_code = 502
