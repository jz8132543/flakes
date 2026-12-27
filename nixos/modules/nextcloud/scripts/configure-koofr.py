"""Reconcile a private local mount over the existing Koofr rclone FUSE mount."""

import json
import os
import subprocess
import sys


PATH = "/mnt/koofr/Services/nextcloud"
MOUNT_POINT = "/Koofr"
STORAGE = "\\OC\\Files\\Storage\\Local"
LEGACY_STORAGE = "\\OC\\Files\\Storage\\DAV"
LEGACY_ROOT = "/dav/Koofr/Applications/Nextcloud"
LEGACY_ROOTS = {
    LEGACY_ROOT,
    "/dav/Koofr/Services/nextcloud",
    '"/dav/Koofr/Applications/Nextcloud"',
    '"/dav/Koofr/Services/nextcloud"',
}


def check_directory_access():
    if (
        not os.path.ismount("/mnt/koofr")
        or not os.path.isdir(PATH)
        or not os.access(PATH, os.R_OK | os.W_OK)
    ):
        raise RuntimeError("Nextcloud cannot access the Koofr rclone mount")


def reconcile(occ):
    def run(*args, data=None):
        result = subprocess.run(
            [occ, *args], input=data, text=True, capture_output=True, check=False
        )
        if result.returncode:
            # occ errors can include backend credentials. Never forward its output.
            raise RuntimeError(f"Nextcloud command failed: {args[0]}")
        return result.stdout

    run("user:info", "i", "--output=json")
    run("app:enable", "files_external")
    mounts = json.loads(run("files_external:list", "--output=json"))
    matches = [mount for mount in mounts if mount["mount_point"] == "/Koofr"]
    if len(matches) > 1:
        raise RuntimeError("Multiple /Koofr mounts; refusing ambiguous changes")
    configuration = {"datadir": PATH}
    options = {"enable_sharing": False, "previews": False}
    scope = {
        "applicable_users": ["i"],
        "applicable_groups": [],
    }
    if matches:
        mount = matches[0]
        if mount["storage"] == LEGACY_STORAGE:
            if (
                mount["authentication_type"] != "password::password"
                or mount["configuration"].get("host") != "app.koofr.net"
                or mount["configuration"].get("root") not in LEGACY_ROOTS
            ):
                raise RuntimeError("Existing /Koofr DAV mount is unrelated; refusing replacement")
            # Keep the administrator's existing access policy when migrating
            # the backend implementation.
            scope = {
                "applicable_users": mount.get("applicable_users", ["i"]),
                "applicable_groups": mount.get("applicable_groups", []),
            }
            # Removing this mount only invalidates Nextcloud's file-cache rows;
            # the external files remain in the same Koofr directory.
            run("files_external:delete", str(mount["mount_id"]), "--yes")
            matches = []
        elif (
            mount["storage"] != STORAGE
            or mount["authentication_type"] != "null::null"
            or mount["configuration"].get("datadir") != PATH
        ):
            raise RuntimeError("Existing /Koofr mount is unrelated; refusing replacement")

    if not matches:
        run("files_external:import", "-", data=json.dumps([{
            "mount_id": None,
            "mount_point": MOUNT_POINT,
            "storage": STORAGE,
            "authentication_type": "null::null",
            "configuration": configuration,
            "options": options,
            **scope,
        }]))
        mounts = json.loads(run("files_external:list", "--output=json"))
        matches = [mount for mount in mounts if mount["mount_point"] == "/Koofr"]
        if len(matches) != 1:
            raise RuntimeError("Nextcloud did not create exactly one Koofr mount")
    mount = matches[0]
    if mount["storage"] != STORAGE or mount["configuration"].get("datadir") != PATH:
        raise RuntimeError("Nextcloud did not create the expected local Koofr mount")
    mount_id = str(mount["mount_id"])
    # The access scope is administrator-managed in Nextcloud. Do not overwrite
    # users or groups here during a service restart or configuration reconcile.
    for key, value in options.items():
        run("files_external:option", mount_id, key, json.dumps(value))
    status = json.loads(run("files_external:verify", mount_id, "--output=json"))
    if status.get("code") != 0:
        raise RuntimeError("Nextcloud Koofr storage verification failed")


def main():
    check_directory_access()
    reconcile(sys.argv[1])
    print("Nextcloud Koofr rclone mount verified; access scope remains administrator-managed")


if __name__ == "__main__":
    try:
        main()
    except Exception:
        print("Nextcloud Koofr setup failed; backend output suppressed", file=sys.stderr)
        sys.exit(1)
