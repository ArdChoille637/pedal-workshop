# SPDX-License-Identifier: MIT
"""Mouser search tests. Mirrors SupplierSearchTests.swift; nothing is sent."""

import os
import sys

import pytest

sys.path.insert(0, os.path.abspath(os.path.join(os.path.dirname(__file__), "..")))

from pedalworkshop import supplier_search
from pedalworkshop.supplier_search import _parse_price, search_all

requests = pytest.importorskip("requests")
KEY = "SECRET-1/x"


class Response:
    def __init__(self, data, status=200):
        self.data = data
        self.status_code = status

    def json(self):
        if isinstance(self.data, Exception):
            raise self.data
        return self.data


@pytest.fixture
def answer(monkeypatch):
    def set_answer(result):
        def post(*args, **kwargs):
            if isinstance(result, Exception):
                raise result
            return result
        monkeypatch.setattr(supplier_search.requests, "post", post)
        return search_all("TL072", KEY)
    return set_answer


@pytest.mark.parametrize("text, currency, expected", [
    ("$1,234.50", "USD", 1234.5), ("$0.125", "USD", 0.125), ("£0.39", "GBP", 0.39), ("0,49 €", "EUR", 0.49),
    ("0,036 €", "EUR", 0.036), ("1.234,50 €", "EUR", 1234.5), ("1,234", "USD", 1234), ("1,234", "EUR", 1.234),
    ("0,125", "USD", 0.125), ("1,234,567", "USD", 1234567), ("kr. 12,50", "SEK", 12.5), ("$.50", "USD", 0.5),
    ("1 234,50", "EUR", 1234.5), ("125", "USD", 125),
])
def test_reads_prices(text, currency, expected):
    assert _parse_price(text, currency) == expected


@pytest.mark.parametrize("text", ["", "call", "-5", "$-5", "12 or 15"])
def test_rejects_other_text(text):
    assert _parse_price(text, "USD") is None


def test_results(answer):
    results, failures = answer(Response({"Errors": [], "SearchResults": {"Parts": [
        {"MouserPartNumber": "579-MCP3008-I/P", "AvailabilityInStock": "5",
         "PriceBreaks": [{"Quantity": 1, "Price": "2,50 €", "Currency": "EUR"}]},
        {"MouserPartNumber": "2-NOPRICE", "PriceBreaks": None},
    ]}}))
    assert failures == []
    assert [(r.price, r.currency, r.in_stock) for r in results] == [(2.5, "EUR", True), (None, "USD", False)]
    assert results[0].url.endswith("/579-MCP3008-I%2FP")


def test_no_match_is_not_a_failure(answer):
    assert answer(Response({"Errors": [], "SearchResults": None})) == ([], [])


@pytest.mark.parametrize("result, expected", [
    (Response(ValueError("x"), 503), "503"),
    (Response({}, 403), "refused"),
    (Response(ValueError("x")), "could not be read"),
    (Response([]), "could not be read"),
    (requests.exceptions.Timeout("apiKey=" + KEY), "timed out"),
    (requests.exceptions.ConnectionError("Max retries exceeded with url: /x?apiKey=" + KEY), "connect"),
    (RuntimeError(KEY), "could not be read"),
])
def test_failures_are_reported_without_the_key(answer, result, expected):
    results, failures = answer(result)
    assert results == []
    assert len(failures) == 1 and expected in failures[0]
    assert "SECRET" not in failures[0]


@pytest.mark.parametrize("status", [200, 403])
def test_api_error_is_shown_without_the_key(answer, status):
    message = "Bad key secret-1/x or SECRET-1%2Fx"
    assert answer(Response({"Errors": [{"Message": message}], "SearchResults": None}, status)) == (
        [], ["Mouser: Bad key (key) or (key)"])
