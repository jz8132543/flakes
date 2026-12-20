"""Reconcile a private external mount using supported occ commands only."""

import base64
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import urllib.error
import urllib.request


ROOT = "/dav/Koofr/Services/nextcloud"
LEGACY_ROOT = "/dav/Koofr/Applications/Nextcloud"


def credential(name):
    value = (Path(os.environ["CREDENTIALS_DIRECTORY"]) / name).read_text().rstrip("\r\n")
    if not value or any(char in value for char in "\r\n\0"):
        raise RuntimeError("Invalid Koofr credential")
    return value


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def prepare_directory(email, password):
    # Do not forward Basic authentication to redirects or accept invalid TLS.
    opener = urllib.request.build_opener(NoRedirect())
    auth = base64.b64encode(f"{email}:{password}".encode()).decode()
    for path in ("/dav/Koofr/Services", ROOT):
        request = urllib.request.Request(
            "https://app.koofr.net" + path,
            method="MKCOL",
            headers={"Authorization": "Basic " + auth},
        )
        try:
            with opener.open(request, timeout=30) as response:
                if response.status != 201:
                    raise RuntimeError("Koofr directory creation failed")
        except urllib.error.HTTPError as error:
            if error.code != 405:
                raise RuntimeError(f"Koofr MKCOL failed (HTTP {error.code})") from None


def reconcile(occ, email, password):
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
    configuration = {
        "host": "app.koofr.net",
        "root": ROOT,
        "secure": True,
        "user": email,
        "password": password,
    }
    options = {"enable_sharing": False, "previews": False}
    if not matches:
        run("files_external:import", "-", data=json.dumps([{
            "mount_id": None,
            "mount_point": "/Koofr",
            "storage": "\\OC\\Files\\Storage\\DAV",
            "authentication_type": "password::password",
            "configuration": configuration,
            "options": options,
            "applicable_users": ["i"],
            "applicable_groups": [],
        }]))
        mounts = json.loads(run("files_external:list", "--output=json"))
        matches = [mount for mount in mounts if mount["mount_point"] == "/Koofr"]
        if len(matches) != 1:
            raise RuntimeError("Nextcloud did not create exactly one Koofr mount")
    mount = matches[0]
    if (mount["storage"] != "\\OC\\Files\\Storage\\DAV"
            or mount["authentication_type"] != "password::password"
            or mount["configuration"].get("host") != configuration["host"]
            or mount["configuration"].get("root") not in (ROOT, LEGACY_ROOT)):
        raise RuntimeError("Existing /Koofr mount has a different backend; refusing to replace it")
    mount_id = str(mount["mount_id"])
    # One atomic scope update, never temporarily make the mount global.
    scope = ["--add-user=i"]
    scope += ["--remove-user=" + user for user in mount["applicable_users"] if user != "i"]
    scope += ["--remove-group=" + group for group in mount["applicable_groups"]]
    run("files_external:applicable", mount_id, *scope)
    for key, value in options.items():
        run("files_external:option", mount_id, key, json.dumps(value))
    for key, value in configuration.items():
        # Pass strings verbatim; keep booleans in the format expected by OCC.
        serialized = json.dumps(value) if isinstance(value, bool) else value
        with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", delete=False) as stream:
            stream.write(serialized)
            value_file = stream.name
        try:
            run("files_external:config", mount_id, key, value_file, "--value-from-file")
        finally:
            Path(value_file).unlink(missing_ok=True)
    status = json.loads(run("files_external:verify", mount_id, "--output=json"))
    if status.get("code") != 0:
        raise RuntimeError("Nextcloud Koofr storage verification failed")


def main():
    email = credential("koofr-email")
    password = credential("koofr-webdav-app-password")
    prepare_directory(email, password)
    reconcile(sys.argv[1], email, password)
    print("Nextcloud Koofr storage verified; access restricted to i")


if __name__ == "__main__":
    try:
        main()
    except Exception:
        # Network/library exceptions may contain credentials or server responses.
        print("Nextcloud Koofr setup failed; credentials and backend output suppressed", file=sys.stderr)
        sys.exit(1)
