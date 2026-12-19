"""Offline tests: dummy credentials only; no Koofr requests."""

import configparser
import importlib.util
import os
from pathlib import Path
import stat
import subprocess
import tempfile
import unittest
from unittest.mock import patch


spec = importlib.util.spec_from_file_location("renderer", os.environ["KOOFR_RENDERER"])
renderer = importlib.util.module_from_spec(spec)
spec.loader.exec_module(renderer)


class CredentialsTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.destination = self.root / "rclone.conf"
        self.email = "test+percent%tag@example.invalid"
        self.password = "dummy_%_secret_not_a_real_password"
        (self.root / "email").write_text(self.email + "\n")
        (self.root / "password").write_text(self.password + "\n")
        self.env = patch.dict(os.environ, {"CREDENTIALS_DIRECTORY": str(self.root)})
        self.env.start()
        self.addCleanup(self.env.stop)

    def test_real_rclone_obscure(self):
        renderer.render(os.environ["RCLONE"], self.destination)
        config = configparser.ConfigParser(interpolation=None)
        config.read(self.destination)
        self.assertEqual(config["koofr"]["user"], self.email)
        self.assertEqual(config["koofr"]["type"], "koofr")
        self.assertEqual(config["koofr-webdav"]["type"], "webdav")
        self.assertEqual(
            config["koofr-webdav"]["url"],
            "https://app.koofr.net/dav/Koofr/Servers",
        )
        self.assertEqual(config["koofr-webdav"]["vendor"], "other")
        self.assertNotEqual(config["koofr"]["password"], self.password)
        self.assertEqual(stat.S_IMODE(self.destination.stat().st_mode), 0o640)
        self.assertNotIn(self.password, self.destination.read_text())
        # `obscure -` reads stdin, and is safe in a network-isolated sandbox.
        self.assertTrue(config["koofr"]["password"])

    def test_password_never_passed_in_argv(self):
        with patch.object(renderer.subprocess, "run") as run:
            run.return_value = subprocess.CompletedProcess([], 0, "obscured\n", "")
            renderer.render("rclone", self.destination)
            args, kwargs = run.call_args
            self.assertEqual(args[0], ["rclone", "obscure", "-"])
            self.assertEqual(kwargs["input"], self.password)
            self.assertTrue(kwargs["capture_output"])

    def test_invalid_credentials_do_not_replace_config(self):
        self.destination.write_text("previous config")
        for name in ("email", "password"):
            original = (self.root / name).read_text()
            for bad in ("", "\n", "value\n[evil]", "value\x00"):
                with self.subTest(name=name, bad=bad):
                    (self.root / name).write_text(bad)
                    with self.assertRaises(ValueError):
                        renderer.render(os.environ["RCLONE"], self.destination)
                    self.assertEqual(self.destination.read_text(), "previous config")
            (self.root / name).write_text(original)

    def test_failed_conversion_leaves_previous_config(self):
        self.destination.write_text("previous config")
        with patch.object(renderer.subprocess, "run", side_effect=OSError("failed")):
            with self.assertRaises(OSError):
                renderer.render("missing-rclone", self.destination)
        self.assertEqual(self.destination.read_text(), "previous config")
        self.assertEqual(list(self.root.glob(".rclone-*")), [])


if __name__ == "__main__":
    unittest.main()
