#!/usr/bin/env python3
"""Validate the deployed auth generator and real HAProxy password checks."""

import base64
import http.client
import json
from pathlib import Path
import re
import shlex
import socket
import stat
import subprocess
import sys
import tempfile
import time


def run(*args, input=None):
    return subprocess.run(args, input=input, capture_output=True, text=True, timeout=15)


def exercise(fixture, root):
    cert = root / "cert.pem"
    key = root / "key.pem"
    result = run(
        "openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256",
        "-nodes", "-days", "1", "-subj", "/CN=auth-test.invalid", "-keyout", str(key), "-out", str(cert),
    )
    assert result.returncode == 0, result.stderr
    cert.write_bytes(cert.read_bytes() + key.read_bytes())
    config = root / "arx8.cfg"
    config.write_text(re.sub(r"(?<=crt )\S+", str(cert), Path(fixture["config"]).read_text()))

    password = "synthetic-correct-password"
    bcrypt = run("htpasswd", "-niB", "-C", "4", "i", input=password + "\n")
    assert bcrypt.returncode == 0, bcrypt.stderr
    bcrypt = bcrypt.stdout.strip().split(":", 1)[1]
    users = {
        "i": bcrypt,
        "second.user": bcrypt.replace("$2y$", "$2b$", 1),
        "third-user": bcrypt.replace("$2y$", "$2a$", 1),
    }
    for flag, username in (("-6", "sha512"),):
        result = run("openssl", "passwd", flag, "-salt", "testsalt", "-stdin", input=password + "\n")
        assert result.returncode == 0, result.stderr
        users[username] = result.stdout.strip()
    users["sha512.rounds"] = users["sha512"].replace("$6$", "$6$rounds=5000$", 1)

    with socket.socket() as listener:
        listener.bind(("127.0.0.1", 0))
        port = listener.getsockname()[1]
    frontend_config = root / "frontend.cfg"
    frontend_config.write_text(f"""global
  maxconn 16
  nbthread 1
defaults
  mode http
  timeout connect 1s
  timeout client 2s
  timeout server 2s
frontend auth-test
  bind 127.0.0.1:{port}
  http-request auth realm service unless {{ http_auth(haproxy-auth) }}
  http-request return status 200 content-type text/plain string authenticated
""")
    candidate = root / "candidate.cfg"
    candidate.write_text("userlist haproxy-auth\n" + "".join(
        f"  user {user} password '{hashed}'\n" for user, hashed in users.items()
    ))
    result = run("haproxy", "-c", "-f", str(frontend_config), "-f", str(candidate))
    assert result.returncode == 0, result.stderr
    secret = root / "credentials"
    output = root / "auth.cfg"
    generator = shlex.split(fixture["generatorCommand"])[0]
    certificate_bundle = shlex.split(fixture["certificateBundle"])[0:1]
    fullchain = root / "fullchain.pem"
    key = root / "key.pem"
    bundle = root / "haproxy.pem"
    destination_group = str(root.stat().st_gid)
    fullchain.write_bytes(b"synthetic certificate chain\n")
    key.write_bytes(b"synthetic private key\n")
    result = run(*certificate_bundle, str(fullchain), str(key), str(bundle), destination_group)
    assert result.returncode == 0, result.stderr
    assert bundle.read_bytes() == fullchain.read_bytes() + key.read_bytes()
    assert stat.S_IMODE(bundle.stat().st_mode) == 0o640
    assert bundle.stat().st_gid == root.stat().st_gid, "certificate bundle did not inherit destination group"
    fullchain.write_bytes(b"replacement certificate chain\n")
    result = run(*certificate_bundle, str(fullchain), str(key), str(bundle), destination_group)
    assert result.returncode == 0, result.stderr
    assert bundle.read_bytes() == fullchain.read_bytes() + key.read_bytes()
    assert bundle.stat().st_gid == root.stat().st_gid, "renewed bundle lost destination group"
    previous_bundle = bundle.read_bytes()
    result = run(
        *certificate_bundle,
        str(root / "missing-fullchain.pem"),
        str(key),
        str(bundle),
        destination_group,
    )
    assert result.returncode != 0
    assert bundle.read_bytes() == previous_bundle, "failed bundle update replaced the active certificate"
    assert not list(root.glob("haproxy.pem.*")), "temporary certificate bundle was not cleaned up"

    legacy_directory = root / "legacy-certificates"
    certificate_directory = root / "certificates"
    legacy_directory.mkdir()
    certificate_directory.mkdir()
    legacy_files = {
        "_.dora.im.crt": b"legacy certificate\n",
        "_.dora.im.key": b"legacy private key\n",
        "_.dora.im.issuer.crt": b"legacy issuer\n",
        "_.dora.im.json": b"legacy lego metadata\n",
    }
    for name, contents in legacy_files.items():
        (legacy_directory / name).write_bytes(contents)
    migration_script = fixture["renewalPreStart"].replace(
        fixture["legacyCertificateDirectory"], str(legacy_directory)
    )

    def migrate_certificate_state():
        result = subprocess.run(
            ["bash", "-euo", "pipefail", "-c", migration_script],
            cwd=root,
            capture_output=True,
            text=True,
            timeout=15,
        )
        assert result.returncode == 0, result.stderr

    migrate_certificate_state()
    for name, contents in legacy_files.items():
        assert (certificate_directory / name).read_bytes() == contents
    (legacy_directory / "_.dora.im.crt").write_bytes(b"must not overwrite migrated cert\n")
    migrate_certificate_state()
    assert (certificate_directory / "_.dora.im.crt").read_bytes() == legacy_files["_.dora.im.crt"]
    (certificate_directory / "_.dora.im.issuer.crt").unlink()
    migrate_certificate_state()
    assert (certificate_directory / "_.dora.im.issuer.crt").read_bytes() == b"legacy issuer\n"

    def generate(value, *, valid=True, config_file=frontend_config):
        previous = output.read_bytes() if output.exists() else None
        secret.write_bytes(value.encode())
        result = run(generator, str(secret), str(config_file), str(output))
        assert (result.returncode == 0) == valid, result.stderr
        if not valid:
            assert output.read_bytes() == previous, "failed generation replaced the working userlist"
            assert not list(root.glob("auth.cfg.*")), "temporary userlist was not cleaned up"
            for line in value.splitlines():
                if ":" in line:
                    assert line not in result.stdout + result.stderr, "credential leaked in diagnostics"

    # Exercise CRLF, blank lines, multiple users, and a final line without LF.
    generate("\r\n" + "\r\n".join(f"{user}:{hashed}" for user, hashed in users.items()))
    expected = "userlist haproxy-auth\n" + "".join(
        f"  user {user} password '{hashed}'\n" for user, hashed in users.items()
    )
    assert output.read_text() == expected
    assert stat.S_IMODE(output.stat().st_mode) == 0o600

    for value in (
        "", "\r\n", "missing-colon", ":missing-user", "i:", "i:plaintext-password",
        "bad user:" + bcrypt, "bad'user:" + bcrypt, "i:" + bcrypt + " # comment",
        "i:" + bcrypt.replace("$04$", "$03$", 1),
        "i:" + bcrypt.replace("$04$", "$32$", 1),
        "i:$apr1$testsalt$" + "a" * 22,
        "i:$1$testsalt$" + "a" * 22,
        "i:$5$testsalt$" + "a" * 43,
        "i:{SHA}" + "a" * 27 + "=", "i:{SSHA}" + "a" * 32,
        "i:" + bcrypt + "\n  user injected insecure-password plaintext",
    ):
        generate(value, valid=False)
    invalid_config = root / "invalid.cfg"
    invalid_config.write_text("this is not a valid HAProxy configuration\n")
    generate("i:" + bcrypt, valid=False, config_file=invalid_config)

    # Validate the full generated arx8 configuration without reading live secrets.
    result = run("haproxy", "-c", "-f", str(config), "-f", str(output))
    assert result.returncode == 0, result.stderr

    def request(username=None, value=None):
        headers = {}
        if username is not None:
            token = base64.b64encode(f"{username}:{value}".encode()).decode()
            headers["Authorization"] = "Basic " + token
        connection = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
        try:
            connection.request("GET", "/", headers=headers)
            response = connection.getresponse()
            response.read()
            return response.status
        finally:
            connection.close()

    with (root / "haproxy.log").open("w+") as log:
        process = subprocess.Popen(
            ["haproxy", "-db", "-f", str(frontend_config), "-f", str(output)], stdout=log, stderr=log
        )
        try:
            deadline = time.monotonic() + 10
            while True:
                assert process.poll() is None, "HAProxy exited before accepting requests"
                try:
                    assert request() == 401
                    break
                except OSError:
                    assert time.monotonic() < deadline, "HAProxy did not become ready"
                    time.sleep(0.05)
            for username in users:
                assert request(username, password) == 200, f"correct password rejected for {username}"
                assert request(username, "incorrect-password") == 401
            assert request("i", bcrypt) == 401, "hash was interpreted as a plaintext password"
            assert request("unknown", password) == 401
        finally:
            process.terminate()
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait(timeout=5)
    print("PASS: ACME state migration, atomic userlist, invalid formats, full arx8 config, and HAProxy authentication")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="haproxy-auth-test-") as directory:
        exercise(json.loads(Path(sys.argv[1]).read_text()), Path(directory))
