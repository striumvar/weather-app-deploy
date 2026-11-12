"""Positive and negative Selenium WebDriver tests for location search."""

import os

import pytest

from selenium import webdriver
from selenium.webdriver.common.by import By
from selenium.webdriver.chrome.options import Options
from selenium.webdriver.support.ui import WebDriverWait
from selenium.webdriver.support import expected_conditions

BASE_URL = os.getenv("BASE_URL", "http://localhost:5000")


@pytest.fixture
def browser():
    """Create a headless Chrome WebDriver instance for each test."""
    options = Options()
    options.add_argument("--headless=new")
    options.add_argument("--no-sandbox")
    options.add_argument("--disable-dev-shm-usage")

    chrome_browser = webdriver.Chrome(options=options)

    yield chrome_browser

    chrome_browser.quit()


def search(browser, text):
    """Open the home page, wait for the search field, and submit text."""
    browser.get(BASE_URL)
    WebDriverWait(browser, 15).until(
        expected_conditions.presence_of_element_located((By.ID, "search"))
    ).send_keys(text)
    browser.find_element(By.CSS_SELECTOR, "button[type='submit']").click()


def test_positive_valid_location_response(browser):
    """Test that a valid location search returns a forecast page."""
    search(browser, "London, United Kingdom")

    WebDriverWait(browser, 30).until(
        expected_conditions.text_to_be_present_in_element(
            (By.TAG_NAME, "h1"),
            "Forecast for London, United Kingdom",
        )
    )

    body_text = browser.find_element(By.TAG_NAME, "body").text

    assert "Day temperature" in body_text
    assert "Night temperature" in body_text
    assert "Humidity" in body_text


def test_negative_invalid_location_response(browser):
    """Test that an invalid location search returns an error response."""
    search(browser, "Minas Tirith")

    WebDriverWait(browser, 15).until(
        expected_conditions.text_to_be_present_in_element(
            (By.TAG_NAME, "body"),
            "Location not found. Please try again."
        )
    )
