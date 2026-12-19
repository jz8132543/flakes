"""Credential and pre-listener policy gate regressions; no production secrets."""

import base64
import importlib.util
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import urllib.error

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey


SOURCE = Path(os.environ.get("CORTENDESK_SOURCE", Path(__file__).parents[1] / "nixos/modules/services/cortendesk"))
HELPER = os.environ.get("CORTENDESK_IDENTITY_HELPER", str(SOURCE.parent / "rustdesk-server/runtime.py"))
spec = importlib.util.spec_from_file_location("identity", SOURCE / "scripts/identity.py")
identity = importlib.util.module_from_spec(spec)
spec.loader.exec_module(identity)


class IdentityGateTest(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.previous = os.getcwd()
        os.chdir(self.temporary.name)
        self.addCleanup(os.chdir, self.previous)
        key = Ed25519PrivateKey.generate()
        self.public = key.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)
        self.credentials = Path("credentials").resolve()
        self.credentials.mkdir()
        (self.credentials / "public-key").write_bytes(key.public_key().public_bytes(
            serialization.Encoding.OpenSSH, serialization.PublicFormat.OpenSSH
        ))
        (self.credentials / "private-key").write_bytes(key.private_bytes(
            serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()
        ))
        (self.credentials / "server-secret").write_text("test-only-server-link")
        environment = patch.dict(os.environ, {
            "CREDENTIALS_DIRECTORY": str(self.credentials),
            "CORTENDESK_IDENTITY_HELPER": HELPER,
            "CORTENDESK_CONSOLE_URL": "http://127.0.0.1:21114",
            "MUST_LOGIN": "Y", "RUSTDESK_API_JWT_KEY": "legacy-test-only",
        })
        environment.start()
        self.addCleanup(environment.stop)

    def invoke(self, mode):
        with patch("sys.argv", ["identity.py", mode, "/test/hbbs", "--key", "_"]), patch.object(os, "execv") as execute:
            identity.main()
            execute.assert_called_once()

    def test_signal_preserves_identity_and_removes_legacy_jwt(self):
        with patch.object(identity, "provision_policy") as policy:
            self.invoke("signal")
            original = Path("id_ed25519").read_bytes()
            self.invoke("signal")
            self.assertEqual(Path("id_ed25519").read_bytes(), original)
            self.assertEqual(base64.b64decode(original)[32:], self.public)
            self.assertEqual(policy.call_count, 2)
            self.assertNotIn("MUST_LOGIN", os.environ)
            self.assertNotIn("RUSTDESK_API_JWT_KEY", os.environ)

    def test_failed_policy_prevents_server_exec(self):
        with patch.object(identity, "provision_policy", side_effect=ValueError("unready")), patch.object(os, "execv") as execute:
            with self.assertRaises(ValueError):
                self.invoke("signal")
            execute.assert_not_called()

    def test_relay_never_needs_or_writes_private_key(self):
        (self.credentials / "private-key").unlink()
        (self.credentials / "server-secret").unlink()
        self.invoke("relay")
        self.assertEqual(os.environ["KEY"], base64.b64encode(self.public).decode())
        self.assertFalse(Path("id_ed25519").exists())

    def test_legacy_env_and_dangling_symlinks_are_rejected(self):
        Path(".env").symlink_to("nonexistent")
        with self.assertRaises(ValueError):
            self.invoke("relay")

    def test_changed_identity_is_never_overwritten(self):
        Path("id_ed25519").write_bytes(b"existing-different-identity")
        with self.assertRaises(ValueError):
            self.invoke("signal")
        self.assertEqual(Path("id_ed25519").read_bytes(), b"existing-different-identity")

    def test_snapshot_schema_requires_explicit_restrictions(self):
        valid = {"mode": "approved", "ip_match": False, "allow": [], "incoming_only": [], "tokens": {}}
        self.assertEqual(identity.approved_snapshot(valid), valid)
        for field, value in [("mode", "open"), ("ip_match", True), ("allow", "all"), ("tokens", [])]:
            with self.subTest(field=field), self.assertRaises(ValueError):
                identity.approved_snapshot(dict(valid, **{field: value}))
        with self.assertRaises(ValueError):
            identity.approved_snapshot({"mode": "approved"})

    def test_policy_atomic_permissions_and_refusal_preserve_old_snapshot(self):
        valid = {"mode": "approved", "ip_match": False, "allow": [], "incoming_only": [], "tokens": {}}
        from io import BytesIO
        opener = unittest.mock.Mock()
        opener.open.return_value = BytesIO(json.dumps(valid).encode())
        with patch.object(identity.urllib.request, "build_opener", return_value=opener):
            identity.provision_policy("http://127.0.0.1:21114", "test-only")
        target = Path("policy_snapshot.json")
        before = target.read_bytes()
        self.assertEqual(target.stat().st_mode & 0o777, 0o600)
        opener.open.return_value = BytesIO(b'{"mode":"open"}')
        with patch.object(identity.urllib.request, "build_opener", return_value=opener), self.assertRaises(ValueError):
            identity.provision_policy("http://127.0.0.1:21114", "test-only")
        self.assertEqual(target.read_bytes(), before)
        opener.open.side_effect = urllib.error.URLError("down")
        with patch.object(identity.urllib.request, "build_opener", return_value=opener), self.assertRaises(urllib.error.URLError):
            identity.provision_policy("http://127.0.0.1:21114", "test-only")
        self.assertEqual(target.read_bytes(), before)

    def test_policy_credentials_never_sent_to_remote_host(self):
        for url in ["http://example.invalid", "https://127.0.0.1", "http://user@127.0.0.1"]:
            with self.subTest(url=url), patch.object(identity.urllib.request, "build_opener") as opener:
                with self.assertRaises(ValueError):
                    identity.provision_policy(url, "test-only")
                opener.assert_not_called()


if __name__ == "__main__":
    unittest.main()
