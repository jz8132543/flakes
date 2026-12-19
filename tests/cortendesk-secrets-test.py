"""Generate only ephemeral test keys; never read production credentials."""

import base64
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest


SCRIPT = sys.argv.pop(1)


class GenerateSecretsTest(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)

    def generate(self, directory):
        return subprocess.run(
            [sys.executable, "-B", SCRIPT],
            env={**os.environ, "XDG_RUNTIME_DIR": str(directory)},
            capture_output=True,
            text=True,
        )

    def test_valid_keys_private_file_and_no_overwrite(self):
        outputs = []
        for _ in range(2):
            result = self.generate(self.root)
            self.assertEqual(result.returncode, 0, result.stderr)
            filename = Path(result.stdout.strip())
            self.assertEqual(filename.parent, self.root)
            self.assertEqual(filename.stat().st_mode & 0o777, 0o600)
            text = filename.read_text()
            match = re.fullmatch(
                r'cortendesk:\n  app_key: "base64:([A-Za-z0-9+/]{43}=)"\n  server_secret: "([0-9a-f]{64})"\n',
                text,
            )
            self.assertIsNotNone(match)
            self.assertEqual(len(base64.b64decode(match[1], validate=True)), 32)
            self.assertEqual(len(bytes.fromhex(match[2])), 32)
            self.assertNotIn(match[1], result.stdout + result.stderr)
            self.assertNotIn(match[2], result.stdout + result.stderr)
            outputs.append((filename, text))
        self.assertNotEqual(outputs[0][0], outputs[1][0])
        self.assertNotEqual(outputs[0][1], outputs[1][1])
        self.assertEqual(outputs[0][0].read_text(), outputs[0][1])

    def test_public_directory_rejected_without_output(self):
        self.root.chmod(0o755)
        result = self.generate(self.root)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.stdout, "")
        self.assertEqual(list(self.root.iterdir()), [])

    def test_symlink_directory_rejected(self):
        link = self.root / "link"
        link.symlink_to(self.root, target_is_directory=True)
        result = self.generate(link)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.stdout, "")
        self.assertEqual(list(self.root.iterdir()), [link])


if __name__ == "__main__":
    unittest.main()
