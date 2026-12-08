"""Exchange rates from open.er-api.com, cached for an hour in the workflow's cache folder.

If open.er-api.com can't be reached, a second source with the same response shape is tried
(ECB reference currencies only); its answer is not cached, so the next run asks the first again.
"""
import json
import os
import re
import time
import urllib.request

API = "https://open.er-api.com/v6/latest/{base}"
FALLBACK_API = "https://allratestoday.com/api/open/latest/{base}"
CACHE_SECONDS = 3600
TIMEOUT_SECONDS = 6  # two tries fit in the workflow's 15-second limit


def _get(url):
    with urllib.request.urlopen(url, timeout=TIMEOUT_SECONDS) as response:
        return json.load(response)


def fetch_rates(base):
    """Rates for one unit of `base`, keyed by upper-case currency code."""
    base = base.upper()
    cache_dir = os.environ.get("TYPEFLUX_CACHE_DIR") or os.path.join(os.getcwd(), ".cache")
    cache = os.path.join(cache_dir, f"rates-{base}.json")
    try:
        if time.time() - os.path.getmtime(cache) < CACHE_SECONDS:
            with open(cache, encoding="utf-8") as file:
                return json.load(file)
    except OSError:
        pass
    try:
        data = _get(API.format(base=base))
    except OSError as error:  # unreachable, timed out or an HTTP error such as 429
        try:
            data = _get(FALLBACK_API.format(base=base))
        except (OSError, ValueError):
            raise error from None
        if data.get("result") != "success":
            raise error from None
        return data["rates"]
    if data.get("result") != "success":
        raise ValueError(f"Unknown currency: {base}")
    rates = data["rates"]
    os.makedirs(cache_dir, exist_ok=True)
    with open(cache, "w", encoding="utf-8") as file:
        json.dump(rates, file)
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
