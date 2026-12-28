#!/usr/bin/env python3
"""Offline checks for the models.dev catalog converter."""
import importlib.util
import io
import json
import tempfile
import unittest
from pathlib import Path
from unittest import mock

SCRIPT = Path(__file__).with_name("refresh-models-dev.py")
SPEC = importlib.util.spec_from_file_location("refresh_models_dev", SCRIPT)
catalog = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(catalog)
SOURCE = "https://models.dev/api.json"


class Response(io.BytesIO):
    def __init__(self, body, status=200):
        super().__init__(body)
        self.status = status

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.close()


def sample_provider(output=128000):
    return {
        "acme": {
            "models": {
                "acme-pro": {
                    "name": "Acme Pro",
                    "limit": {"context": 256000, "output": output},
                    "modalities": {"input": ["text", "image"]},
                    "reasoning": True,
                    "reasoning_options": [
                        {"type": "toggle"},
                        {"type": "effort", "values": ["Low", "HIGH"]},
                    ],
                    "cost": {
                        "input": "1.5", "output": 6, "cache_read": 0.1, "cache_write": -1,
                    },
                },
                "empty": {"name": "Not enough metadata"},
            }
        },
        "broken": {"models": []},
    }


class ModelCatalogConverterTests(unittest.TestCase):
    def test_entry_keeps_supported_fields_only(self):
        raw = sample_provider()["acme"]["models"]["acme-pro"]
        row = catalog.entry(raw)
        self.assertEqual(row["name"], "Acme Pro")
        self.assertEqual(row["context"], 256000)
        self.assertEqual(row["output"], 128000)
        self.assertEqual(row["input"], ["text", "image"])
        self.assertIs(row["reasoning"], True)
        self.assertEqual(row["efforts"], ["low", "high"])
        self.assertEqual(row["cost"], {"input": 1.5, "output": 6.0, "cacheRead": 0.1})
        self.assertEqual(catalog.entry({}), {})

    def test_numbers_reject_booleans_negatives_and_non_finites(self):
        self.assertIsNone(catalog.decimal(True))
        self.assertIsNone(catalog.decimal(-1))
        self.assertIsNone(catalog.decimal("nan"))
        self.assertIsNone(catalog.decimal(float("inf")))
        self.assertEqual(catalog.decimal("2.5"), 2.5)
        self.assertEqual(catalog.tokens(128000), 128000)
        self.assertIsNone(catalog.tokens(0))

    def test_trim_drops_empty_providers_and_models(self):
        trimmed = catalog.trim(sample_provider())
        self.assertEqual(list(trimmed), ["acme"])
        self.assertEqual(list(trimmed["acme"]), ["acme-pro"])

    def test_trim_refuses_an_empty_result(self):
        with self.assertRaises(ValueError):
            catalog.trim({"acme": {"models": {}}})

    def test_refresh_writes_trimmed_snapshot_and_keeps_generated_at_when_unchanged(self):
        with tempfile.TemporaryDirectory() as folder:
            target = Path(folder) / "models.dev.json"
            first = json.dumps(sample_provider(128000)).encode()
            with mock.patch.object(catalog.urllib.request, "urlopen", return_value=Response(first)):
                catalog.refresh(target, SOURCE)
            document = json.loads(target.read_text())
            self.assertEqual(document["source"], SOURCE)
            self.assertIn("generatedAt", document)
            self.assertEqual(document["models"], catalog.trim(sample_provider(128000)))
            original = target.read_bytes()

            with mock.patch.object(catalog.urllib.request, "urlopen", return_value=Response(first)):
                catalog.refresh(target, SOURCE)
            self.assertEqual(target.read_bytes(), original)

            second = json.dumps(sample_provider(64000)).encode()
            with mock.patch.object(catalog.urllib.request, "urlopen", return_value=Response(second)):
                catalog.refresh(target, SOURCE)
            updated = json.loads(target.read_text())
            self.assertEqual(updated["models"]["acme"]["acme-pro"]["output"], 64000)

    def test_failed_fetch_leaves_the_previous_snapshot_alone(self):
        with tempfile.TemporaryDirectory() as folder:
            target = Path(folder) / "models.dev.json"
            target.write_text("previous")
            with mock.patch.object(catalog.urllib.request, "urlopen", return_value=Response(b"null", 503)):
                with self.assertRaises(ValueError):
                    catalog.refresh(target, SOURCE)
            self.assertEqual(target.read_text(), "previous")


if __name__ == "__main__":
    unittest.main()
