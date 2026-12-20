import copy
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import unittest
from unittest.mock import patch


spec = importlib.util.spec_from_file_location("configure", os.environ["NEXTCLOUD_KOOFR"])
configure = importlib.util.module_from_spec(spec)
spec.loader.exec_module(configure)


class ReconcileTest(unittest.TestCase):
    def setUp(self):
        self.mounts = []
        self.calls = []
        self.status = 0
        self.email = "test@example.invalid"
        self.password = "001234"

    def occ(self, argv, *, input, **kwargs):
        self.assertNotIn(self.email, argv)
        self.assertNotIn(self.password, argv)
        self.calls.append(argv)
        command = argv[1]
        output = ""
        if command == "files_external:list":
            output = json.dumps(self.mounts)
        elif command == "files_external:import":
            mounts = json.loads(input)
            self.assertEqual(mounts[0]["applicable_users"], ["i"])
            self.assertEqual(mounts[0]["applicable_groups"], [])
            self.assertFalse(mounts[0]["options"]["enable_sharing"])
            mounts[0]["mount_id"] = 42
            self.mounts.extend(mounts)
        elif command == "files_external:config":
            self.assertEqual(argv[-1], "--value-from-file")
            self.mounts[0]["configuration"][argv[3]] = Path(argv[4]).read_text()
        elif command == "files_external:verify":
            output = json.dumps({"code": self.status})
        return subprocess.CompletedProcess(argv, 0, stdout=output, stderr="")

    def reconcile(self):
        with patch.object(configure.subprocess, "run", side_effect=self.occ):
            configure.reconcile("occ", self.email, self.password)

    def test_create_and_rotate_without_duplicate_or_secret_argv(self):
        self.reconcile()
        self.password = 'new "password"'
        self.reconcile()
        self.assertEqual(len(self.mounts), 1)
        self.assertEqual(self.mounts[0]["configuration"]["password"], self.password)
        self.assertEqual(self.mounts[0]["configuration"]["secure"], "true")
        self.assertEqual(sum(call[1] == "files_external:import" for call in self.calls), 1)
        self.assertTrue(
            all(
                not Path(call[4]).exists()
                for call in self.calls
                if call[1] == "files_external:config"
            )
        )

    def test_existing_legacy_root_is_migrated(self):
        self.reconcile()
        self.mounts[0]["configuration"]["root"] = configure.LEGACY_ROOT
        self.reconcile()
        self.assertEqual(self.mounts[0]["configuration"]["root"], configure.ROOT)

    def test_numeric_password_stays_string(self):
        self.reconcile()
        self.assertEqual(self.mounts[0]["configuration"]["password"], "001234")

    def test_scope_is_restricted_in_one_command(self):
        self.reconcile()
        self.mounts[0]["applicable_users"] = ["another"]
        self.mounts[0]["applicable_groups"] = ["staff"]
        self.reconcile()
        scope = [call for call in self.calls if call[1] == "files_external:applicable"][-1]
        self.assertEqual(scope[3:], ["--add-user=i", "--remove-user=another", "--remove-group=staff"])
        self.assertNotIn("--remove-all", scope)

    def test_collision_is_not_overwritten(self):
        self.reconcile()
        self.mounts[0]["configuration"]["host"] = "other.invalid"
        before = copy.deepcopy(self.mounts)
        with self.assertRaises(RuntimeError):
            self.reconcile()
        self.assertEqual(self.mounts, before)

    def test_duplicates_fail_closed(self):
        self.reconcile()
        self.mounts.append(copy.deepcopy(self.mounts[0]))
        with self.assertRaises(RuntimeError):
            self.reconcile()

    def test_verify_zero_exit_is_not_success(self):
        self.status = 1
        with self.assertRaises(RuntimeError):
            self.reconcile()

    def test_errors_do_not_forward_backend_secrets(self):
        result = subprocess.CompletedProcess([], 1, stdout=self.password, stderr=self.email)
        with patch.object(configure.subprocess, "run", return_value=result):
            with self.assertRaises(RuntimeError) as error:
                configure.reconcile("occ", self.email, self.password)
        self.assertNotIn(self.password, str(error.exception))
        self.assertNotIn(self.email, str(error.exception))


if __name__ == "__main__":
    unittest.main()
