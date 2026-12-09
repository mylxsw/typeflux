import contextlib
import importlib.util
import io
import json
import os
from pathlib import Path
import runpy
import sys
import tempfile
import time
import unittest
from unittest.mock import call, patch

FX = Path(__file__).resolve().parents[2] / "Sources/Typeflux/WorkflowGallery/fx"


class ExchangeRateCacheTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.cache = Path(directory.name)
        environment = patch.dict(os.environ, {
            "TYPEFLUX_CACHE_DIR": str(self.cache),
            "TYPEFLUX_OPTION_TO": "usd,eur,jpy",
        })
        environment.start()
        self.addCleanup(environment.stop)
        spec = importlib.util.spec_from_file_location("rates", FX / "rates.py")
        self.rates = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.rates)
        module = patch.dict(sys.modules, {"rates": self.rates})
        module.start()
        self.addCleanup(module.stop)
        request = patch.object(self.rates, "_get")
        self.get = request.start()
        self.addCleanup(request.stop)
        self.primary = self.rates.API.format(base="USD")
        self.fallback = self.rates.FALLBACK_API.format(base="USD")
        self.fallback_file = self.cache / "rates-fallback-USD.json"

    def test_fx_and_rate_share_fallback_cache_and_retry_primary(self):
        self.get.side_effect = [
            OSError("primary unavailable"),
            {"result": "success", "rates": {"JPY": 160}},
            OSError("primary still unavailable"),
        ]

        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            with patch.object(sys, "argv", ["main.py", "100 usd jpy"]):
                runpy.run_path(str(FX / "main.py"), run_name="__main__")
            with patch.object(sys, "argv", ["table.py", "usd"]):
                runpy.run_path(str(FX / "table.py"), run_name="__main__")

        self.assertIn("100 USD = 16,000.00 JPY", output.getvalue())
        self.assertIn("1 USD = 160.0000 JPY", output.getvalue())
        self.assertEqual(self.get.call_args_list, [
            call(self.primary), call(self.fallback), call(self.primary),
        ])
        self.assertTrue(self.fallback_file.is_file())
        self.assertFalse((self.cache / "rates-USD.json").exists())

    def test_primary_recovery_takes_priority_over_fallback_cache(self):
        self.fallback_file.write_text('{"JPY": 160}', encoding="utf-8")
        self.get.return_value = {"result": "success", "rates": {"JPY": 161, "VND": 26000}}

        self.assertEqual(self.rates.fetch_rates("usd"), {"JPY": 161, "VND": 26000})
        self.assertEqual(self.rates.fetch_rates("USD"), {"JPY": 161, "VND": 26000})
        self.get.assert_called_once_with(self.primary)

    def test_existing_primary_cache_is_reused(self):
        (self.cache / "rates-USD.json").write_text('{"VND": 26000}', encoding="utf-8")
        self.fallback_file.write_text('{"JPY": 160}', encoding="utf-8")

        self.assertEqual(self.rates.fetch_rates("USD"), {"VND": 26000})
        self.get.assert_not_called()

    def test_fallback_cache_is_specific_to_the_base_currency(self):
        self.fallback_file.write_text('{"JPY": 160}', encoding="utf-8")
        self.get.side_effect = [
            OSError("primary unavailable"),
            {"result": "success", "rates": {"JPY": 175}},
        ]

        self.assertEqual(self.rates.fetch_rates("EUR"), {"JPY": 175})
        self.assertEqual(self.get.call_args_list, [
            call(self.rates.API.format(base="EUR")),
            call(self.rates.FALLBACK_API.format(base="EUR")),
        ])

    def test_expired_or_corrupt_fallback_cache_is_refreshed(self):
        for cached, age in [('{"JPY": 150}', self.rates.CACHE_SECONDS + 5), ("{", 0)]:
            with self.subTest(cached=cached):
                self.fallback_file.write_text(cached, encoding="utf-8")
                stamp = time.time() - age
                os.utime(self.fallback_file, (stamp, stamp))
                self.get.reset_mock()
                self.get.side_effect = [
                    OSError("primary unavailable"),
                    {"result": "success", "rates": {"JPY": 160}},
                ]

                self.assertEqual(self.rates.fetch_rates("USD"), {"JPY": 160})
                self.assertEqual(self.get.call_args_list, [call(self.primary), call(self.fallback)])
                self.assertEqual(json.loads(self.fallback_file.read_text(encoding="utf-8")), {"JPY": 160})

    def test_failed_or_invalid_fallback_is_not_cached(self):
        for response in [OSError("fallback unavailable"), {"result": "success", "rates": []}]:
            with self.subTest(response=response):
                self.get.side_effect = [OSError("primary unavailable"), response]

                with self.assertRaisesRegex(OSError, "primary unavailable"):
                    self.rates.fetch_rates("USD")
                self.assertFalse(self.fallback_file.exists())

    def test_valid_fallback_is_returned_when_writing_cache_fails(self):
        self.get.side_effect = [
            OSError("primary unavailable"),
            {"result": "success", "rates": {"JPY": 160}},
        ]

        with patch.object(self.rates.os, "replace", side_effect=PermissionError):
            self.assertEqual(self.rates.fetch_rates("USD"), {"JPY": 160})
        self.assertEqual(list(self.cache.iterdir()), [])
