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

    def test_cdn_mtls_and_new_namespace_sops_round_trip(self):
        with tempfile.TemporaryDirectory(prefix="project-secrets-test-") as directory:
            base = Path(directory)
            root = base / "repo"
            root.mkdir()
            secret_dir = root / "secrets"
            secret_dir.mkdir(mode=0o700)
            work = base / "work"
            work.mkdir(mode=0o700)
            identity = work / "age-identity.txt"
            subprocess.run(
                ["age-keygen", "-pq=false", "-o", str(identity)],
                check=True,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            recipient = subprocess.run(
                ["age-keygen", "-y", str(identity)], check=True, text=True, capture_output=True
            ).stdout.strip()
            host_identity = work / "host-age-identity.txt"
            subprocess.run(
                ["age-keygen", "-pq=false", "-o", str(host_identity)],
                check=True,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            host_recipient = subprocess.run(
                ["age-keygen", "-y", str(host_identity)], check=True, text=True, capture_output=True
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
                ca_key = work / "offline" / "cdn-ca-key.pem"
                encrypted = project_secrets.cdn_init(root, ca_key)
                self.assertEqual(encrypted, secret_dir / "cdn.yaml")
                self.assertEqual(ca_key.stat().st_mode & 0o777, 0o600)
                self.assertEqual(ca_key.parent.stat().st_mode & 0o777, 0o700)
                ciphertext = encrypted.read_text(encoding="utf-8")
                self.assertNotIn("BEGIN PRIVATE KEY", ciphertext)
                values = project_secrets.decrypt(encrypted)
                self.assertEqual(
                    set(values["cdn"]),
                    {"etcd_ca", "etcd_client_cert", "etcd_client_key", "etcd_client_csr"},
                )
                self.assertIn("BEGIN CERTIFICATE", values["cdn"]["etcd_client_cert"])
                self.assertIn("BEGIN PRIVATE KEY", values["cdn"]["etcd_client_key"])
                with self.assertRaises(ValueError):
                    project_secrets.cdn_init(root, ca_key)

                host_file = project_secrets.cdn_provision_host(root, "new-edge", host_recipient)
                host_ciphertext = host_file.read_text(encoding="utf-8")
                self.assertNotIn("BEGIN PRIVATE KEY", host_ciphertext)
                self.assertIn("etcd_client_key", host_ciphertext)
                os.environ["SOPS_AGE_KEY_FILE"] = str(host_identity)
                host_values = project_secrets.decrypt(host_file)
                self.assertEqual(host_values["cdn"], values["cdn"])
                self.assertEqual(host_file, root / "secrets/cdn-hosts/new-edge.yaml")
                os.environ["SOPS_AGE_KEY_FILE"] = str(identity)

                generated = project_secrets.generated_value("token", 32)
                fresh = project_secrets.create_encrypted_file(
                    root, "secrets/fresh.yaml", {"test/generated": generated}
                )
                self.assertEqual(project_secrets.decrypt(fresh)["test"]["generated"], generated)
                self.assertNotIn(generated, fresh.read_text(encoding="utf-8"))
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
