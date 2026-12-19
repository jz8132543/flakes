"""Prepare CortenDesk's runtime-only application credentials."""

import base64
import importlib.util
import json
import os
import shlex
import sys
import tempfile
from pathlib import Path


def secret(directory, name):
    value = (directory / name).read_bytes().decode("utf-8")
    if not value or "\0" in value:
        raise ValueError("invalid credential")
    return value


def atomic_file(path, content, mode, uid=0, gid=0):
    fd, temporary = tempfile.mkstemp(prefix=".prepare-", dir=path.parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as stream:
            stream.write(content)
            stream.flush()
            os.fsync(stream.fileno())
            os.fchmod(stream.fileno(), mode)
            os.fchown(stream.fileno(), uid, gid)
        os.replace(temporary, path)
    finally:
        Path(temporary).unlink(missing_ok=True)


def laravel_env(value):
    # Illuminate\Support\Env in locked Laravel 13.45.0 coerces reserved words
    # and removes matching outer quotes. Wrap single-line strings once so it
    # returns the exact credential. Its unquoting regex does not span newlines.
    return value if "\n" in value else '"' + value + '"'


def prepare(configuration, credentials, destination, identity_helper):
    admin = secret(credentials, "admin-password")
    app_key = secret(credentials, "app-key").strip()
    server_secret = secret(credentials, "server-secret")
    oidc_secret = secret(credentials, "oidc-secret")
    # ServerLink::secret and OidcService::clientSecret trim these upstream.
    if server_secret != server_secret.strip() or oidc_secret != oidc_secret.strip():
        raise ValueError(
            "server/OIDC credential has unsupported surrounding whitespace"
        )
    if (
        not app_key.startswith("base64:")
        or len(base64.b64decode(app_key[7:], validate=True)) != 32
    ):
        raise ValueError("APP_KEY must be a stable Laravel AES-256 key")

    spec = importlib.util.spec_from_file_location("rustdesk_identity", identity_helper)
    identity = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(identity)
    public = base64.b64encode(
        identity.public_bytes((credentials / "public-key").read_bytes())
    ).decode()

    environment = {
        "APP_KEY": app_key,
        "CORTENDESK_ADMIN_PASSWORD": admin,
        "CORTENDESK_SERVER_SECRET": server_secret,
        "CORTENDESK_PUBLIC_KEY": public,
    }
    destination.mkdir(mode=0o711, parents=True, exist_ok=True)
    os.chmod(destination, 0o711)
    atomic_file(
        destination / "environment.sh",
        "".join(
            f"export {name}={shlex.quote(laravel_env(value))}\n"
            for name, value in environment.items()
        ),
        0o600,
    )
    configuration.update(adminPassword=admin, oidcSecret=oidc_secret, publicKey=public)
    # Verified image layer: Alpine's php:8.5-fpm www-data is uid/gid 82.
    atomic_file(
        destination / "bootstrap.json", json.dumps(configuration), 0o400, 82, 82
    )


if __name__ == "__main__":
    try:
        prepare(
            json.loads(Path(sys.argv[1]).read_text()),
            Path(os.environ["CREDENTIALS_DIRECTORY"]),
            Path(sys.argv[2]),
            sys.argv[3],
        )
    except Exception:
        # Serializers may embed credentials in exceptions.
        raise SystemExit(
            "CortenDesk runtime preparation failed; check credential formats and runtime paths"
        ) from None
