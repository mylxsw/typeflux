"""Exchange rates from open.er-api.com, cached for an hour in the workflow's cache folder.

When the primary request fails, use a separate one-hour cache for the fallback source
(ECB reference currencies only). A fallback cache hit never skips the primary lookup.
"""
import json
import os
import re
import tempfile
import time
import urllib.request

API = "https://open.er-api.com/v6/latest/{base}"
FALLBACK_API = "https://allratestoday.com/api/open/latest/{base}"
CACHE_SECONDS = 3600
TIMEOUT_SECONDS = 6  # two tries fit in the workflow's 15-second limit


def _get(url):
    with urllib.request.urlopen(url, timeout=TIMEOUT_SECONDS) as response:
        return json.load(response)


def _read_cache(path):
    try:
        if time.time() - os.path.getmtime(path) < CACHE_SECONDS:
            with open(path, encoding="utf-8") as file:
                rates = json.load(file)
            if isinstance(rates, dict) and rates:
                return rates
    except (OSError, ValueError):
        pass
    return None


def _write_cache(path, rates):
    directory = os.path.dirname(path)
    os.makedirs(directory, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=directory) as staging:
        pending = os.path.join(staging, "rates.json")
        with open(pending, "w", encoding="utf-8") as file:
            json.dump(rates, file)
        os.replace(pending, path)


def fetch_rates(base):
    """Rates for one unit of `base`, keyed by upper-case currency code."""
    base = base.upper()
    cache_dir = os.environ.get("TYPEFLUX_CACHE_DIR") or os.path.join(os.getcwd(), ".cache")
    cache = os.path.join(cache_dir, f"rates-{base}.json")
    rates = _read_cache(cache)
    if rates is not None:
        return rates

    try:
        data = _get(API.format(base=base))
    except OSError as error:  # unreachable, timed out or an HTTP error such as 429
        fallback_cache = os.path.join(cache_dir, f"rates-fallback-{base}.json")
        rates = _read_cache(fallback_cache)
        if rates is not None:
            return rates

        try:
            data = _get(FALLBACK_API.format(base=base))
        except (OSError, ValueError):
            raise error from None
        if not isinstance(data, dict) or data.get("result") != "success":
            raise error from None
        rates = data.get("rates")
        if not isinstance(rates, dict) or not rates:
            raise error from None
        try:
            _write_cache(fallback_cache, rates)
        except OSError:
            # A cache failure should not discard a successful fallback response.
            pass
        return rates

    if data.get("result") != "success":
        raise ValueError(f"Unknown currency: {base}")
    rates = data["rates"]
    _write_cache(cache, rates)
    return rates


def parse(words, default_target="usd"):
    """`100 usd jpy`, `100usd to jpy`, `50 eur` → (amount, source, target)."""
    text = " ".join(words).lower().replace(",", "")
    match = re.fullmatch(r"\s*([\d.]+)?\s*([a-z]{3})?\s*(?:to|in|=)?\s*([a-z]{3})?\s*", text)
    if not match:
        raise ValueError("Try: 100 usd jpy")
    amount = float(match.group(1) or 1)
    source = match.group(2) or "usd"
    target = match.group(3) or default_target
    if target == source:
        target = "eur" if source == "usd" else "usd"
    return amount, source.upper(), target.upper()
