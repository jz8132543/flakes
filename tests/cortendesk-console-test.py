"""Runtime credential serialization tests, not container or login acceptance."""

import base64
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey


spec = importlib.util.spec_from_file_location("console", sys.argv.pop(1))
console = importlib.util.module_from_spec(spec)
spec.loader.exec_module(console)
HELPER = sys.argv.pop(1)


class ConsoleRuntimeTest(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.credentials = self.root / "credentials"
        self.credentials.mkdir()
        self.destination = self.root / "runtime"
        self.values = {
            "admin-password": "test-only 'quoted' \"double\" \\ literal\nsecond line",
            "app-key": "base64:" + base64.b64encode(bytes(range(32))).decode(),
            "oidc-secret": "test-oidc-only",
            "server-secret": "test-server-only",
        }
        for name, value in self.values.items():
            (self.credentials / name).write_text(value)
        key = Ed25519PrivateKey.generate()
        (self.credentials / "public-key").write_bytes(key.public_key().public_bytes(
            serialization.Encoding.OpenSSH, serialization.PublicFormat.OpenSSH
        ))
        self.settings = {"iceServers": ["stun:stun.chat.bilibili.com:3478", "stun:stun.miwifi.com:3478"], "adminEmail": None}

    def prepare(self):
        # Production runs as root to chown UID82; unprivileged build tests only
        # replace the ownership syscall, asserting the requested owner separately.
        with patch.object(os, "fchown") as chown:
            console.prepare(dict(self.settings), self.credentials, self.destination, HELPER)
            self.assertIn(unittest.mock.call(unittest.mock.ANY, 82, 82), chown.call_args_list)

    def test_shell_serialization_and_json_preserve_special_bytes(self):
        self.prepare()
        data = json.loads((self.destination / "bootstrap.json").read_text())
        self.assertEqual(data["adminPassword"], self.values["admin-password"])
        self.assertEqual(data["oidcSecret"], self.values["oidc-secret"])
        self.assertEqual(data["iceServers"], self.settings["iceServers"])
        self.assertEqual(self.destination.stat().st_mode & 0o777, 0o711)
        self.assertEqual((self.destination / "environment.sh").stat().st_mode & 0o777, 0o600)
        self.assertEqual((self.destination / "bootstrap.json").stat().st_mode & 0o777, 0o400)
        script = '. "$1"; exec "$2" -c \'import json,os; print(json.dumps(dict(os.environ)))\''
        environment = json.loads(subprocess.check_output(
            ["sh", "-ec", script, "test", str(self.destination / "environment.sh"), sys.executable],
            env={"PATH": os.environ["PATH"]}, text=True,
        ))
        self.assertNotIn("DB_PASSWORD", environment)
        self.assertEqual(environment["CORTENDESK_ADMIN_PASSWORD"], console.laravel_env(self.values["admin-password"]))
        self.assertNotIn("private-key", (self.destination / "environment.sh").read_text())

    def test_repeat_and_rotation_replace_runtime_files(self):
        self.prepare()
        first = (self.destination / "environment.sh").read_bytes()
        self.prepare()
        self.assertEqual((self.destination / "environment.sh").read_bytes(), first)
        new = "replacement-only ' \" \\"
        (self.credentials / "admin-password").write_text(new)
        self.prepare()
        self.assertEqual(json.loads((self.destination / "bootstrap.json").read_text())["adminPassword"], new)
        self.assertEqual(list(self.destination.glob(".prepare-*")), [])

    def test_invalid_credentials_never_publish_runtime_files(self):
        for name, value in [("app-key", "base64:invalid"), ("admin-password", ""), ("server-secret", " test "), ("oidc-secret", "test\n")]:
            old = (self.credentials / name).read_text()
            (self.credentials / name).write_text(value)
            with self.subTest(name=name):
                with self.assertRaises((ValueError, TypeError)):
                    console.prepare(dict(self.settings), self.credentials, self.destination, HELPER)
                self.assertFalse(self.destination.exists())
            (self.credentials / name).write_text(old)

    def test_missing_key_never_publishes_runtime_files(self):
        (self.credentials / "public-key").unlink()
        with self.assertRaises(FileNotFoundError):
            console.prepare(dict(self.settings), self.credentials, self.destination, HELPER)
        self.assertFalse(self.destination.exists())

    def test_atomic_write_failure_preserves_previous_file(self):
        path = self.root / "existing"
        path.write_text("original")
        with patch.object(os, "fchown", side_effect=PermissionError("test")):
            with self.assertRaises(PermissionError):
                console.atomic_file(path, "replacement", 0o600)
        self.assertEqual(path.read_text(), "original")
        self.assertEqual(list(self.root.glob(".prepare-*")), [])


if __name__ == "__main__":
    unittest.main()
