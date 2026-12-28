#!/usr/bin/env python3
from __future__ import annotations

import importlib.util
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(os.environ["PROJECT_SECRETS_SCRIPT"])
spec = importlib.util.spec_from_file_location("project_secrets", SCRIPT)
project_secrets = importlib.util.module_from_spec(spec)
spec.loader.exec_module(project_secrets)


class ProjectSecretsTest(unittest.TestCase):
    def test_key_and_random_value_helpers(self):
        parts = project_secrets.key_parts("matrix/oidc-secret")
        self.assertEqual(parts, ("matrix", "oidc-secret"))
        self.assertEqual(project_secrets.sops_index(parts), '["matrix"]["oidc-secret"]')
        with self.assertRaises(ValueError):
            project_secrets.key_parts("../escape")
        self.assertEqual(len(project_secrets.generated_value("hex", 16)), 32)
        self.assertEqual(len(project_secrets.generated_value("xray-short-id", 8)), 16)
        self.assertGreaterEqual(len(project_secrets.generated_value("token", 32)), 40)

    def test_new_namespace_sops_round_trip_and_no_overwrite(self):
        with tempfile.TemporaryDirectory(prefix="project-secrets-test-") as directory:
            root = Path(directory) / "repo"
            root.mkdir()
            (root / "secrets").mkdir(mode=0o700)
            identity = root.parent / "age-identity.txt"
            subprocess.run(
                ["age-keygen", "-pq=false", "-o", str(identity)],
                check=True,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            recipient = subprocess.run(
                ["age-keygen", "-y", str(identity)], check=True, text=True, capture_output=True
            ).stdout.strip()
            (root / ".sops.yaml").write_text(
                "creation_rules:\n"
                "  - path_regex: '^secrets/.*\\.yaml$'\n"
                "    key_groups:\n"
                "      - age:\n"
                f"          - {recipient}\n",
                encoding="ascii",
            )

            old_root = project_secrets.ROOT
            old_identity = os.environ.get("SOPS_AGE_KEY_FILE")
            project_secrets.ROOT = root
            os.environ["SOPS_AGE_KEY_FILE"] = str(identity)
            try:
                generated = project_secrets.generated_value("token", 32)
                encrypted = project_secrets.create_encrypted_file(
                    root, "secrets/fresh.yaml", {"test/generated": generated}
                )
                self.assertEqual(project_secrets.decrypt(encrypted)["test"]["generated"], generated)
                self.assertNotIn(generated, encrypted.read_text(encoding="utf-8"))
                with self.assertRaises(ValueError):
                    project_secrets.create_encrypted_file(
                        root, "secrets/fresh.yaml", {"test/another": "test-only-value"}
                    )
            finally:
                project_secrets.ROOT = old_root
                if old_identity is None:
                    os.environ.pop("SOPS_AGE_KEY_FILE", None)
                else:
                    os.environ["SOPS_AGE_KEY_FILE"] = old_identity


if __name__ == "__main__":
    unittest.main(verbosity=2)
