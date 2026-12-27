import copy
import importlib.util
import json
import os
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

    def occ(self, argv, *, input, **kwargs):
        self.calls.append(argv)
        command = argv[1]
        output = ""
        if command == "files_external:list":
            output = json.dumps(self.mounts)
        elif command == "files_external:import":
            mounts = json.loads(input)
            self.assertEqual(len(mounts), 1)
            self.assertEqual(mounts[0]["mount_point"], "/Koofr")
            self.assertEqual(mounts[0]["storage"], configure.STORAGE)
            self.assertEqual(mounts[0]["authentication_type"], "null::null")
            self.assertEqual(mounts[0]["configuration"], {"datadir": configure.PATH})
            self.assertFalse(mounts[0]["options"]["enable_sharing"])
            mounts[0]["mount_id"] = 42
            self.mounts.extend(mounts)
        elif command == "files_external:delete":
            self.mounts = [mount for mount in self.mounts if str(mount["mount_id"]) != argv[2]]
        elif command == "files_external:option":
            self.mounts[0]["options"][argv[3]] = json.loads(argv[4])
        elif command == "files_external:verify":
            output = json.dumps({"code": self.status})
        return subprocess.CompletedProcess(argv, 0, stdout=output, stderr="")

    def reconcile(self):
        with patch.object(configure.subprocess, "run", side_effect=self.occ):
            configure.reconcile("occ")

    def legacy_mount(self, root=configure.LEGACY_ROOT, users=None, groups=None):
        self.mounts = [{
            "mount_point": "/Koofr",
            "storage": configure.LEGACY_STORAGE,
            "authentication_type": "password::password",
            "configuration": {"host": "app.koofr.net", "root": root},
            "options": {"enable_sharing": False, "previews": False},
            "applicable_users": ["i"] if users is None else users,
            "applicable_groups": [] if groups is None else groups,
            "mount_id": 7,
        }]

    def test_migrate_existing_webdav_mount_to_local_rclone_path(self):
        self.legacy_mount()
        self.reconcile()
        self.assertEqual(len(self.mounts), 1)
        self.assertEqual(self.mounts[0]["storage"], configure.STORAGE)
        self.assertEqual(self.mounts[0]["configuration"], {"datadir": configure.PATH})
        self.assertEqual(sum(call[1] == "files_external:delete" for call in self.calls), 1)
        self.assertEqual(sum(call[1] == "files_external:import" for call in self.calls), 1)

    def test_quoted_legacy_root_is_migrated(self):
        self.legacy_mount('"/dav/Koofr/Services/nextcloud"')
        self.reconcile()
        self.assertEqual(self.mounts[0]["configuration"]["datadir"], configure.PATH)

    def test_reconcile_existing_local_mount_without_duplicate(self):
        self.reconcile()
        self.assertEqual(self.mounts[0]["applicable_users"], ["i"])
        self.assertEqual(self.mounts[0]["applicable_groups"], [])
        self.calls.clear()
        self.reconcile()
        self.assertEqual(len(self.mounts), 1)
        self.assertEqual(sum(call[1] == "files_external:import" for call in self.calls), 0)
        self.assertEqual(sum(call[1] == "files_external:delete" for call in self.calls), 0)
        self.assertEqual(sum(call[1] == "files_external:applicable" for call in self.calls), 0)

    def test_administrator_scope_is_preserved(self):
        self.reconcile()
        self.mounts[0]["applicable_users"] = ["alice"]
        self.mounts[0]["applicable_groups"] = ["staff"]
        self.calls.clear()
        self.reconcile()
        self.assertEqual(self.mounts[0]["applicable_users"], ["alice"])
        self.assertEqual(self.mounts[0]["applicable_groups"], ["staff"])
        self.assertEqual(sum(call[1] == "files_external:applicable" for call in self.calls), 0)

    def test_legacy_scope_is_preserved_during_migration(self):
        self.legacy_mount(users=["alice"], groups=["staff"])
        self.reconcile()
        self.assertEqual(self.mounts[0]["applicable_users"], ["alice"])
        self.assertEqual(self.mounts[0]["applicable_groups"], ["staff"])

    def test_collision_is_not_overwritten(self):
        self.legacy_mount(root="/dav/Other/Storage")
        before = copy.deepcopy(self.mounts)
        with self.assertRaises(RuntimeError):
            self.reconcile()
        self.assertEqual(self.mounts, before)
        self.assertEqual(sum(call[1] == "files_external:delete" for call in self.calls), 0)

    def test_duplicate_mounts_fail_closed(self):
        self.legacy_mount()
        self.mounts.append(copy.deepcopy(self.mounts[0]))
        before = copy.deepcopy(self.mounts)
        with self.assertRaises(RuntimeError):
            self.reconcile()
        self.assertEqual(self.mounts, before)

    def test_verify_zero_exit_is_not_success(self):
        self.status = 1
        with self.assertRaises(RuntimeError):
            self.reconcile()

    def test_errors_do_not_forward_backend_output(self):
        result = subprocess.CompletedProcess([], 1, stdout="sensitive output", stderr="details")
        with patch.object(configure.subprocess, "run", return_value=result):
            with self.assertRaises(RuntimeError) as error:
                configure.reconcile("occ")
        self.assertNotIn("sensitive output", str(error.exception))
        self.assertNotIn("details", str(error.exception))

    def test_requires_existing_readable_and_writable_rclone_mount(self):
        with (
            patch.object(configure.os.path, "ismount", return_value=True),
            patch.object(configure.os.path, "isdir", return_value=True),
            patch.object(configure.os, "access", return_value=True),
        ):
            configure.check_directory_access()
        with patch.object(configure.os.path, "isdir", return_value=False):
            with self.assertRaises(RuntimeError):
                configure.check_directory_access()
        with (
            patch.object(configure.os.path, "ismount", return_value=False),
            patch.object(configure.os.path, "isdir", return_value=True),
            patch.object(configure.os, "access", return_value=True),
        ):
            with self.assertRaises(RuntimeError):
                configure.check_directory_access()
        with (
            patch.object(configure.os.path, "ismount", return_value=True),
            patch.object(configure.os.path, "isdir", return_value=True),
            patch.object(configure.os, "access", return_value=False),
        ):
            with self.assertRaises(RuntimeError):
                configure.check_directory_access()


if __name__ == "__main__":
    unittest.main()
