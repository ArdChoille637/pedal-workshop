# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Pedal Workshop Contributors
"""Supplier search -- Mouser is the ONLY live searcher.

The Shopify stores (Tayda, Love My Switches, Mammoth) block their public
endpoints and are retired; they exist only as reference suppliers and are never
called here.

Mouser Search API v1:
    POST https://api.mouser.com/api/v1/search/keyword?apiKey=<KEY>
    headers: Content-Type: application/json, Accept: application/json
    body: {"SearchByKeywordRequest": {"keyword": <query>, "records": 8,
           "startingRecord": 0, "searchOptions": "",
           "searchWithYourSignUpLanguage": ""}}
"""

import re
import urllib.parse
from typing import List, Tuple, Optional

from .models import SearchResult

try:
    import requests  # type: ignore
except Exception:  # pragma: no cover
    requests = None  # type: ignore

MOUSER_ENDPOINT = "https://api.mouser.com/api/v1/search/keyword"

# "1,234" is a thousand in some countries and one point two in others.
_COMMA_GROUPS = {"USD", "GBP", "CAD", "AUD", "NZD", "JPY"}


class MouserError(Exception):
    """A failed search. The message is safe to show: it never holds the key."""


def _parse_price(text: str, currency: str) -> Optional[float]:
    """Reads "$1,234.50", "0,49 €" or "kr. 12". Port of Money.parse in Swift.

    Returns None for text that is not one non-negative amount.
    """
    m = re.search(r"[0-9](?:.*[0-9])?", text, re.DOTALL)
    if not m:
        return None
    before = text[:m.start()]
    if re.search("[-\u2212(]", before):
        return None
    number = re.sub(r"[\s'\u2019]", "", m.group(0))
    # ".50" has its decimal point before the first digit.
    if before.endswith(".") and not any(c.isalpha() for c in before):
        number = "0." + number
    if not re.fullmatch(r"[0-9.,]+", number):
        return None

    last = max(number.rfind("."), number.rfind(","))
    if last < 0:
        return float(number)
    mark = number[last]
    whole, decimals = re.sub("[.,]", "", number[:last]), number[last + 1:]
    groups_thousands = number.count(mark) > 1 or (
        mark == "," and "." not in number and len(decimals) == 3
        and whole != "0" and currency in _COMMA_GROUPS)
    return float(whole + ("" if groups_thousands else ".") + decimals)


def _parse_availability(raw) -> int:
    """AvailabilityInStock string -> int; 0 if unparseable."""
    if raw is None:
        return 0
    m = re.search(r"\d+", str(raw))
    return int(m.group(0)) if m else 0


_STATUS_MESSAGES = {
    401: "The API key was rejected. Check it in Settings.",
    # Mouser uses 403 both for bad keys and for used-up call limits.
    403: "The request was refused. Check the API key in Settings; "
         "the call limit may also be reached.",
    429: "Too many requests. Try again later.",
}


def search_mouser(query: str, api_key: str, timeout: float = 15.0) -> List[SearchResult]:
    """Search Mouser by keyword. Returns [] without a query or key.

    Raises MouserError when Mouser refuses the request or its answer can't be
    read. Network errors from `requests` pass through; their text contains the
    key, so never show it.
    """
    if requests is None:
        raise MouserError("The 'requests' package is not installed.")
    if not query or not api_key:
        return []

    url = MOUSER_ENDPOINT + "?apiKey=" + urllib.parse.quote(api_key)
    headers = {"Content-Type": "application/json", "Accept": "application/json"}
    body = {
        "SearchByKeywordRequest": {
            "keyword": query,
            "records": 8,
            "startingRecord": 0,
            "searchOptions": "",
            "searchWithYourSignUpLanguage": "",
        }
    }

    resp = requests.post(url, json=body, headers=headers, timeout=timeout)
    try:
        data = resp.json()
    except ValueError:
        data = None
    # Mouser reports problems in an Errors list, sometimes with status 200.
    errors = data.get("Errors") if isinstance(data, dict) else None
    if errors:
        message = errors[0].get("Message") or "Mouser reported an error."
        # Error texts can quote the key.
        for secret in (api_key, urllib.parse.quote(api_key, safe="")):
            message = re.sub(re.escape(secret), "(key)", message, flags=re.IGNORECASE)
        raise MouserError(message)
    if resp.status_code != 200:
        raise MouserError(_STATUS_MESSAGES.get(
            resp.status_code, "The server answered with error {}.".format(resp.status_code)))
    if not isinstance(data, dict):
        raise MouserError("The answer could not be read.")

    parts = (data.get("SearchResults") or {}).get("Parts") or []
    results: List[SearchResult] = []
    for part in parts:
        mpn = part.get("ManufacturerPartNumber") or ""
        mouser_pn = part.get("MouserPartNumber") or ""
        description = part.get("Description") or ""
        availability = _parse_availability(part.get("AvailabilityInStock"))

        breaks = part.get("PriceBreaks") or []
        price: Optional[float] = None
        currency = "USD"
        if breaks:
            chosen = None
            for b in breaks:
                if int(b.get("Quantity", 0) or 0) == 1:
                    chosen = b
                    break
            if chosen is None:
                chosen = breaks[0]
            currency = chosen.get("Currency") or "USD"
            # A price of 0 means Mouser has none.
            price = _parse_price(str(chosen.get("Price") or ""), currency) or None

        url_detail: Optional[str] = None
        if mouser_pn:
            url_detail = "https://www.mouser.com/ProductDetail/" + urllib.parse.quote(mouser_pn, safe="")

        results.append(SearchResult(
            supplier_slug="mouser",
            supplier_name="Mouser",
            sku=mouser_pn,
            title=description or mpn,
            price=price,
            currency=currency,
            in_stock=availability > 0,
            url=url_detail,
        ))
    return results


def search_all(
    query: str, mouser_key: Optional[str]
) -> Tuple[List[SearchResult], List[str]]:
    """Run all live searchers (Mouser only).

    Returns (results, failures) where `failures` is a list of human-readable
    notes describing searchers that could not run.
    """
    results: List[SearchResult] = []
    failures: List[str] = []

    if not mouser_key:
        failures.append("Mouser: no API key set (add one in Settings -- free at mouser.com/api-hub).")
        return results, failures

    try:
        results.extend(search_mouser(query, mouser_key))
    # The text of other exceptions can contain the request URL with the key.
    except MouserError as exc:
        failures.append("Mouser: {}".format(exc))
    except requests.exceptions.Timeout:
        failures.append("Mouser: The search timed out.")
    except requests.exceptions.RequestException:
        failures.append("Mouser: Could not connect. Check your network.")
    except Exception:
        failures.append("Mouser: The answer could not be read.")

    return results, failures
