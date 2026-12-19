import importlib.util
import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import mock_open, patch


SOURCE = Path(
    os.environ.get(
        "KILO_MODEL_FETCHER",
        Path(__file__).parents[1] / "home-manager/modules/desktop/vscode/fetch-models.py",
    )
)
SPEC = importlib.util.spec_from_file_location("kilo_model_fetcher", SOURCE)
FETCHER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(FETCHER)

MERGER_SOURCE = Path(
    os.environ.get(
        "KILO_CONFIG_MERGER",
        Path(__file__).parents[1] / "home-manager/modules/desktop/vscode/merge-config.py",
    )
)
MERGER_SPEC = importlib.util.spec_from_file_location("kilo_config_merger", MERGER_SOURCE)
MERGER = importlib.util.module_from_spec(MERGER_SPEC)
MERGER_SPEC.loader.exec_module(MERGER)


class KiloModelCatalogTest(unittest.TestCase):
    def test_fetch_uses_credential_and_deduplicates_models(self):
        with tempfile.TemporaryDirectory() as directory:
            credential = Path(directory) / "api-key"
            credential.write_text("secret-key\n", encoding="utf-8")
            response = mock_open(read_data='{"data":[{"id":"b"},{"id":"a"},{"id":"a"}]}')()
            with patch.object(FETCHER.urllib.request, "urlopen", return_value=response) as urlopen:
                models = FETCHER.fetch_model_ids("https://example.invalid/v1/models", credential)

        self.assertEqual(models, ["a", "b"])
        request = urlopen.call_args.args[0]
        self.assertEqual(request.get_header("Authorization"), "Bearer secret-key")

    def test_empty_catalog_does_not_replace_existing_cache(self):
        with tempfile.TemporaryDirectory() as directory:
            credential = Path(directory) / "api-key"
            catalog = Path(directory) / "models.json"
            credential.write_text("key", encoding="utf-8")
            catalog.write_text('{"models":["old-model"]}\n', encoding="utf-8")
            response = mock_open(read_data='{"data":[]}')()
            with patch.object(FETCHER.urllib.request, "urlopen", return_value=response):
                with self.assertRaisesRegex(ValueError, "no usable models"):
                    models = FETCHER.fetch_model_ids("https://example.invalid/v1/models", credential)
                    FETCHER.write_catalog(catalog, models)
            self.assertEqual(json.loads(catalog.read_text())["models"], ["old-model"])

    def test_catalog_write_is_valid_and_private(self):
        with tempfile.TemporaryDirectory() as directory:
            catalog = Path(directory) / "state" / "models.json"
            FETCHER.write_catalog(catalog, ["api/model"])
            payload = json.loads(catalog.read_text(encoding="utf-8"))
            self.assertEqual(payload["models"], ["api/model"])
            self.assertEqual(catalog.stat().st_mode & 0o777, 0o600)


class KiloConfigMergeTest(unittest.TestCase):
    def _write_managed(self, directory: str) -> Path:
        managed_path = Path(directory) / "managed.json"
        managed_path.write_text(
            json.dumps(
                {
                    "$schema": "https://app.kilo.ai/config.json",
                    "disabled_providers": [],
                    "permission": "allow",
                    "plugin": [
                        "file:///home/tippy/.config/kilo/plugins/model-catalog.js",
                        "file:///home/tippy/.config/kilo/plugins/star-codex.js",
                    ],
                    "provider": {
                        "api": {
                            "name": "API",
                            "npm": "@ai-sdk/openai-compatible",
                            "options": {"baseURL": "https://api.dora.im/v1"},
                            "models": {},
                        }
                    },
                }
            ),
            encoding="utf-8",
        )
        return managed_path

    def test_fresh_creation_writes_private_regular_file(self):
        with tempfile.TemporaryDirectory() as directory:
            managed_path = self._write_managed(directory)
            target = Path(directory) / "kilo" / "kilo.jsonc"
            MERGER.sync_config(target, managed_path)

            self.assertFalse(target.is_symlink())
            self.assertTrue(target.is_file())
            self.assertEqual(target.stat().st_mode & 0o777, 0o600)
            data = json.loads(target.read_text(encoding="utf-8"))
            self.assertEqual(data["provider"]["api"]["options"]["baseURL"], "https://api.dora.im/v1")
            self.assertEqual(len(data["plugin"]), 2)

    def test_merge_preserves_jsonc_user_providers_and_plugins(self):
        with tempfile.TemporaryDirectory() as directory:
            managed_path = self._write_managed(directory)
            target = Path(directory) / "kilo.jsonc"
            target.write_text(
                """{
  // Top-level comment
  "permission": "ask",
  "plugin": [
    "file:///home/tippy/.config/kilo/plugins/star-codex.js",
    "file:///home/tippy/.config/kilo/plugin/custom.js",
  ],
  /* Block comment */
  "provider": {
    "api": {
      "name": "OldAPI",
      "options": {
        "apiKey": "user-secret-key",
        "baseURL": "https://old.example.invalid/v1",
      },
    },
    "relay": {
      "name": "ThirdPartyRelay",
      "npm": "@ai-sdk/openai-compatible",
      "options": {
        "baseURL": "https://relay.example.com/v1",
        "apiKey": "relay-key",
      },
      "models": {
        "gpt-5": { "name": "GPT 5" },
      },
    },
  },
}
""",
                encoding="utf-8",
            )
            MERGER.sync_config(target, managed_path)

            data = json.loads(target.read_text(encoding="utf-8"))
            self.assertEqual(data["permission"], "ask")
            self.assertEqual(
                data["plugin"],
                [
                    "file:///home/tippy/.config/kilo/plugins/star-codex.js",
                    "file:///home/tippy/.config/kilo/plugin/custom.js",
                    "file:///home/tippy/.config/kilo/plugins/model-catalog.js",
                ],
            )
            self.assertEqual(data["provider"]["api"]["name"], "API")
            self.assertEqual(data["provider"]["api"]["options"]["baseURL"], "https://api.dora.im/v1")
            self.assertEqual(data["provider"]["api"]["options"]["apiKey"], "user-secret-key")
            self.assertEqual(data["provider"]["relay"]["options"]["baseURL"], "https://relay.example.com/v1")
            self.assertEqual(data["provider"]["relay"]["options"]["apiKey"], "relay-key")
            self.assertIn("gpt-5", data["provider"]["relay"]["models"])

    def test_replaces_readonly_symlink_with_writable_file(self):
        with tempfile.TemporaryDirectory() as directory:
            managed_path = self._write_managed(directory)
            store_file = Path(directory) / "store-kilo.jsonc"
            store_file.write_text(
                json.dumps({"provider": {"custom": {"name": "Custom"}}}),
                encoding="utf-8",
            )
            store_file.chmod(0o444)

            target = Path(directory) / "kilo.jsonc"
            target.symlink_to(store_file)

            MERGER.sync_config(target, managed_path)

            self.assertFalse(target.is_symlink())
            self.assertTrue(target.is_file())
            self.assertEqual(target.stat().st_mode & 0o777, 0o600)
            data = json.loads(target.read_text(encoding="utf-8"))
            self.assertIn("custom", data["provider"])
            self.assertIn("api", data["provider"])

    def test_malformed_jsonc_fails_without_overwriting_existing_file(self):
        with tempfile.TemporaryDirectory() as directory:
            managed_path = self._write_managed(directory)
            target = Path(directory) / "kilo.jsonc"
            original = "{ invalid jsonc"
            target.write_text(original, encoding="utf-8")

            with self.assertRaises(json.JSONDecodeError):
                MERGER.sync_config(target, managed_path)

            self.assertEqual(target.read_text(encoding="utf-8"), original)


if __name__ == "__main__":
    unittest.main()
