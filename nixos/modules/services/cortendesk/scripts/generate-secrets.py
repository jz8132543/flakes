"""Generate initial application keys in a private runtime file, never in stdout."""

import base64
import os
from pathlib import Path
import secrets
import stat
import sys
import tempfile


def main():
    directory = Path(os.environ["XDG_RUNTIME_DIR"])
    info = directory.lstat()
    if (
        not stat.S_ISDIR(info.st_mode)
        or info.st_uid != os.geteuid()
        or info.st_mode & 0o077
    ):
        raise ValueError("XDG_RUNTIME_DIR must be a private directory owned by you")
    app_key = "base64:" + base64.b64encode(secrets.token_bytes(32)).decode("ascii")
    server_secret = secrets.token_hex(32)
    fd, filename = tempfile.mkstemp(prefix="cortendesk-secrets-", suffix=".yaml", dir=directory)
    try:
        with os.fdopen(fd, "w", encoding="ascii") as stream:
            os.fchmod(stream.fileno(), 0o600)
            stream.write(
                f'cortendesk:\n  app_key: "{app_key}"\n  server_secret: "{server_secret}"\n'
            )
            stream.flush()
            os.fsync(stream.fileno())
    except BaseException:
        Path(filename).unlink(missing_ok=True)
        raise
    print(filename)


if __name__ == "__main__":
    try:
        main()
    except (KeyError, OSError, ValueError):
        sys.exit("Key generation failed; set XDG_RUNTIME_DIR to your private user runtime directory")
