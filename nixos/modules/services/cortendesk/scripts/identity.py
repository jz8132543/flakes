"""Reuse the established identity conversion, without the legacy API/JWT contract."""

import base64
import importlib.util
import json
import os
from pathlib import Path
import sys
import tempfile
import urllib.parse
import urllib.request


def load_identity_helper():
    spec = importlib.util.spec_from_file_location(
        "rustdesk_identity", os.environ["CORTENDESK_IDENTITY_HELPER"]
    )
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def approved_snapshot(value):
    if not isinstance(value, dict) or value.get("mode") != "approved" or value.get("ip_match") is not False:
        raise ValueError("approved-only policy with IP matching disabled is required")
    for field in ("allow", "incoming_only"):
        if not isinstance(value.get(field), list) or not all(isinstance(x, str) for x in value[field]):
            raise ValueError("invalid policy device list")
    if not isinstance(value.get("tokens"), dict) or not all(
        isinstance(k, str) and isinstance(v, str) for k, v in value["tokens"].items()
    ):
        raise ValueError("invalid policy token mapping")
    return value


def provision_policy(url, secret):
    endpoint = urllib.parse.urlsplit(url)
    if endpoint.scheme != "http" or endpoint.hostname != "127.0.0.1" or "@" in endpoint.netloc:
        raise ValueError("policy bootstrap requires the protected loopback console")
    request = urllib.request.Request(
        url.rstrip("/") + "/api/server/policy", headers={"Authorization": "Bearer " + secret}
    )
    # Do not allow a proxy or redirect to disclose the server-link credential.
    class NoRedirect(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, req, fp, code, msg, headers, newurl):
            return None

    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect)
    with opener.open(request, timeout=15) as response:
        body = response.read(4 * 1024 * 1024 + 1)
    if len(body) > 4 * 1024 * 1024:
        raise ValueError("oversized policy snapshot")
    approved_snapshot(json.loads(body))
    target = Path("policy_snapshot.json")
    if target.is_symlink():
        raise ValueError("refusing a symlinked policy snapshot")
    fd, temporary = tempfile.mkstemp(prefix=".policy-", dir=".")
    try:
        with os.fdopen(fd, "wb") as stream:
            stream.write(body)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(temporary, target)
    finally:
        Path(temporary).unlink(missing_ok=True)


def main():
    helper = load_identity_helper()
    mode = sys.argv[1]
    if mode == "public":
        print(base64.b64encode(helper.public_bytes(Path(sys.argv[2]).read_bytes())).decode())
        return
    if Path(".env").exists() or Path(".env").is_symlink():
        raise ValueError("legacy .env requires explicit operator review")
    credentials = Path(os.environ["CREDENTIALS_DIRECTORY"])
    public = helper.public_bytes((credentials / "public-key").read_bytes())
    encoded = base64.b64encode(public)
    if mode == "signal":
        private = helper.sodium_private((credentials / "private-key").read_bytes(), public)
        helper.provision_identity(private, encoded)
        secret = (credentials / "server-secret").read_text().strip()
        if not secret or any(x in secret for x in "\r\n\0"):
            raise ValueError("invalid server-link secret")
        os.environ["CORTENDESK_SERVER_SECRET"] = secret
        provision_policy(os.environ["CORTENDESK_CONSOLE_URL"], secret)
        os.environ["KEY"] = "_"
    elif mode == "relay":
        os.environ["KEY"] = encoded.decode()
    else:
        raise ValueError("unknown server role")
    # Never inject the previous forapi-only MUST_LOGIN/JWT configuration.
    for name in ("MUST_LOGIN", "RUSTDESK_API_JWT_KEY"):
        os.environ.pop(name, None)
    os.execv(sys.argv[2], sys.argv[2:])


if __name__ == "__main__":
    try:
        main()
    except Exception:
        raise SystemExit("CortenDesk identity/policy setup failed; check credentials, identity and console readiness") from None
