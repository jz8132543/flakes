"""Render rclone config using systemd credentials, never argv or the Nix store."""

import configparser
import os
from pathlib import Path
import subprocess
import sys
import tempfile


def render(rclone, destination):
    credentials = Path(os.environ["CREDENTIALS_DIRECTORY"])
    values = {}
    for name in ("email", "password"):
        value = (credentials / name).read_text().rstrip("\r\n")
        if not value or any(c in value for c in "\r\n\x00"):
            raise ValueError(f"Invalid {name} credential (empty or multiline)")
        values[name] = value

    # Obscuring is reversible, not encryption: the output remains a secret.
    result = subprocess.run(
        [rclone, "obscure", "-"],
        input=values["password"],
        text=True,
        capture_output=True,
        check=True,
    )
    config = configparser.ConfigParser(interpolation=None)
    config["koofr"] = {
        "type": "koofr",
        "endpoint": "https://app.koofr.net",
        "user": values["email"],
        "password": result.stdout.strip(),
    }
    config["koofr-webdav"] = {
        "type": "webdav",
        "url": "https://app.koofr.net/dav/Koofr/Servers",
        "vendor": "other",
        "user": values["email"],
        "password": result.stdout.strip(),
    }
    destination = Path(destination)
    fd, staging = tempfile.mkstemp(prefix=".rclone-", dir=destination.parent)
    try:
        with os.fdopen(fd, "w") as stream:
            config.write(stream)
            stream.flush()
            os.fsync(stream.fileno())
            os.fchmod(stream.fileno(), 0o640)
        os.replace(staging, destination)
    finally:
        Path(staging).unlink(missing_ok=True)


if __name__ == "__main__":
    try:
        render(*sys.argv[1:])
    except Exception:
        # Do not serialize exceptions from a credential-handling subprocess.
        sys.exit("Could not render Koofr configuration; check credential files and permissions.")
