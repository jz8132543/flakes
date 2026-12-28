#!/usr/bin/env python3
"""Exercise the real CDN binaries in a private Nix build network namespace."""

from base64 import b64decode
from contextlib import contextmanager, ExitStack
import hashlib
import http.client
import json
import os
from pathlib import Path
import secrets
import select
import signal
import socket
import ssl
import subprocess
import sys
import tempfile
import time
import tomllib

import tomli_w


def run(*args, check=True, env=None):
    result = subprocess.run(args, timeout=10, capture_output=True, text=True, env=env)
    if check and result.returncode:
        raise RuntimeError(f"{args[0]} failed: {result.stderr}")
    return result


@contextmanager
def service(*args, env=None, stop=signal.SIGTERM, stdout=None):
    proc = subprocess.Popen(args, env=env, stdout=stdout)
    try:
        yield proc
    finally:
        proc.send_signal(stop)
        try:
            proc.wait(timeout=3)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait(timeout=2)


def ready(proc, probe, label, timeout=12):
    deadline = time.monotonic() + timeout
    error = None
    while time.monotonic() < deadline:
        if proc.poll() is not None:
            raise AssertionError(f"{label} exited with {proc.returncode}")
        try:
            if probe():
                return
        except (OSError, http.client.HTTPException) as exc:
            error = exc
        time.sleep(0.1)
    raise AssertionError(f"timed out waiting for {label}: {error}")


def certificates(host):
    run("openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256",
        "-nodes", "-days", "2", "-subj", "/CN=CDN test CA", "-keyout", "ca.key", "-out", "ca.pem",
        "-addext", "basicConstraints=critical,CA:TRUE", "-addext", "keyUsage=critical,keyCertSign,cRLSign")
    for name, usage, san in (
        ("gateway", "serverAuth", "IP:127.0.0.1"),
        ("client", "clientAuth", "DNS:edge.invalid"),
        # Both negative tests would pass certificate verification if forwarded.
        ("origin", "serverAuth", f"DNS:{host},DNS:changed.invalid,DNS:unlisted.invalid,IP:127.0.0.1"),
    ):
        Path("extensions").write_text(
            "basicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\n"
            f"extendedKeyUsage={usage}\nsubjectAltName={san}\n"
        )
        run("openssl", "req", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256", "-nodes",
            "-subj", f"/CN={name}", "-keyout", f"{name}.key", "-out", f"{name}.csr")
        run("openssl", "x509", "-req", "-in", f"{name}.csr", "-CA", "ca.pem", "-CAkey", "ca.key",
            "-CAcreateserial", "-days", "2", "-extfile", "extensions", "-out", f"{name}.pem")


def nginx(name, address, config):
    root = Path.cwd()
    conf = root / f"{name}.conf"
    conf.write_text(f"""daemon off;
master_process off;
pid {root}/{name}.pid;
error_log stderr warn;
events {{ worker_connections 128; }}
http {{
  access_log off;
  client_body_temp_path {root}/client;
  proxy_temp_path {root}/proxy;
  fastcgi_temp_path {root}/fastcgi;
  uwsgi_temp_path {root}/uwsgi;
  scgi_temp_path {root}/scgi;
  server {{
    listen {address} ssl;
    http2 on;
    ssl_certificate {root}/{name}.pem;
    ssl_certificate_key {root}/{name}.key;
    {config}
  }}
}}
""")
    return service("nginx", "-e", "stderr", "-p", f"{root}/", "-c", conf)


def get(endpoint, path, *, headers=None, context=None):
    conn = (http.client.HTTPSConnection(endpoint, timeout=2, context=context) if context
            else http.client.HTTPConnection(endpoint, timeout=2))
    try:
        conn.request("GET", path, headers=headers or {})
        with conn.getresponse() as response:
            return response.status, response.headers, response.read()
    finally:
        conn.close()


def tls_request(port, host, address="127.0.0.1"):
    context = ssl.create_default_context(cafile="ca.pem")
    with socket.create_connection((address, port), timeout=1) as sock:
        with context.wrap_socket(sock, server_hostname=host) as tls:
            tls.sendall(f"GET / HTTP/1.1\r\nHost: {host}\r\nConnection: close\r\n\r\n".encode())
            with http.client.HTTPResponse(tls) as response:
                response.begin()
                return response.status == 200 and response.read() == f"origin:{host}".encode()


def rejected(port, name):
    # Python omits SNI for an IP literal while still verifying the IP SAN.
    with socket.create_connection(("127.0.0.1", port), timeout=1) as sock:
        try:
            with ssl.create_default_context(cafile="ca.pem").wrap_socket(sock, server_hostname=name):
                raise AssertionError(f"unexpected TLS handshake for {name}")
        except (ConnectionResetError, ssl.SSLEOFError):
            pass


def exercise(f, stack):
    root = Path.cwd()
    host, prefix = f["host"], f["prefix"]
    certificates(host)
    # Even the strict config check initializes Pingora's native root store.
    os.environ["SSL_CERT_FILE"] = str(root / "ca.pem")
    origin = stack.enter_context(nginx("origin", "127.0.0.1:18443", 'return 200 "origin:$ssl_server_name";'))
    ready(origin, lambda: tls_request(18443, host), "TLS origin")
    assert tls_request(18443, "unlisted.invalid")

    api, peer = f'http://{f["api"]}', f'http://{f["peer"]}'
    etcd = stack.enter_context(service(
        "etcd", "--name=test", f"--data-dir={root}/etcd", "--log-level=error",
        f"--listen-client-urls={api}", f"--advertise-client-urls={api}",
        f"--listen-peer-urls={peer}", f"--initial-advertise-peer-urls={peer}", f"--initial-cluster=test={peer}",
        env=os.environ | {f"ETCD_{k}": v for k, v in f["etcd"].items()},
    ))
    ready(etcd, lambda: get(f["api"], "/health")[0] == 200, "etcd")
    local = ["etcdctl", f"--endpoints={api}", "--command-timeout=2s"]
    gateway_config = f["gatewayConfig"].replace("@CA@", str(root / "ca.pem"))
    gateway = stack.enter_context(nginx("gateway", f["gateway"], gateway_config))
    client = ssl.create_default_context(cafile="ca.pem")
    client.load_cert_chain("client.pem", "client.key")
    ready(gateway, lambda: get(f["gateway"], "/v3/kv/range", context=client)[0] == 403, "mTLS gateway")
    anonymous = ["etcdctl", f'--endpoints=https://{f["gateway"]}', "--cacert=ca.pem", "--command-timeout=2s"]
    edge = anonymous + ["--cert=client.pem", "--key=client.key"]
    assert run(*anonymous, "get", prefix, check=False).returncode != 0
    assert run(*edge, "put", "forbidden", "test", check=False).returncode != 0
    assert not run(*local, "get", "forbidden").stdout

    cfg = tomllib.loads(Path(f["settings"]).read_text())
    upstream = cfg["streams"]["cdn"]["sni_routes"][host]
    assert list(cfg["upstreams"]) == [upstream]
    cfg["upstreams"][upstream]["addrs"] = ["127.0.0.1:18443"]
    metrics = cfg["servers"]["metrics"]["addr"]
    publish = [sys.executable, f["publisher"], f["api"], prefix, "settings.toml"]
    Path("settings.toml").write_text(tomli_w.dumps(cfg))
    for role in ("direct", "shared"):
        run("pingap", "-t", "--strict", "-c", str(root / "settings.toml"), env=os.environ | f[role])
    run(*publish)
    data = json.loads(run(*edge, "get", prefix + "/", "--prefix", "-w", "json").stdout)
    release = json.loads(run(*local, "get", "/releases" + prefix, "-w", "json").stdout)["kvs"][0]
    assert {kv["mod_revision"] for kv in data["kvs"]} == {release["mod_revision"]}
    assert b"$ENV:PINGAP_EDGE_ADDR" in b"".join(b64decode(kv["value"]) for kv in data["kvs"])
    basic = prefix + "/basic.toml"
    original = run(*edge, "get", basic, "--print-value-only").stdout
    run(*local, "put", basic, original + "\n# online edit")
    run(*publish)
    assert "online edit" in run(*edge, "get", basic, "--print-value-only").stdout
    # Watch from a known revision, not a sleep-dependent race with subscription startup.
    revision = int(release["mod_revision"]) + 1
    with service(*edge, "watch", basic, f"--rev={revision}", stdout=subprocess.PIPE) as watcher:
        assert select.select([watcher.stdout], [], [], 4)[0] and watcher.stdout.readline().strip() == b"PUT"

    url = f["clientUrl"].replace("@CERT@", str(root / "client.pem")).replace("@KEY@", str(root / "client.key"))
    env = os.environ | {"PINGAP_CONF": url, "TOKIO_WORKER_THREADS": "1"}
    command = ["pingap", "--autoreload", "--strict"]
    direct = f["direct"]
    port = int(direct["PINGAP_EDGE_ADDR"].rsplit(":", 1)[1])
    http_port = direct["PINGAP_HTTP_ADDR"].rsplit(":", 1)[1]
    with service(*command, env=env | direct, stop=signal.SIGINT) as pingap:
        ready(pingap, lambda: tls_request(port, host), "direct IPv4 SNI")
        assert tls_request(port, host, "::1"), "direct IPv6 SNI"
        rejected(port, "unlisted.invalid")
        rejected(port, "127.0.0.1")
        for address in ("127.0.0.1", "[::1]"):
            status, headers, _ = get(f"{address}:{http_port}", "/path?x=1", headers={"Host": host})
            assert status in (301, 302, 307, 308) and headers["Location"] == f"https://{host}/path?x=1", (status, headers)
        status, _, body = get(metrics, "/ping")
        assert status == 200 and b"pong" in body, (status, body[:128])
        status, _, body = get(metrics, "/metrics")
        assert status == 200 and b"pingap" in body.lower(), (status, body[:128])
    print("PASS: atomic release, online edits, mTLS Range/Watch, write denial, dual-stack SNI and HTTP, metrics")

    shared = f["shared"]
    port = int(shared["PINGAP_EDGE_ADDR"].rsplit(":", 1)[1])
    pingap = stack.enter_context(service(*command, env=env | shared, stop=signal.SIGINT))
    ready(pingap, lambda: tls_request(port, host), "shared Pingap stream")
    pingap_target = f["route"]["pingap-cdn"]["target"].rsplit(":", 1)[1]
    Path("haproxy.cfg").write_text(f"""global
  maxconn 128
defaults
  mode tcp
  timeout connect 5s
  timeout client 15m
  timeout server 15m
frontend ingress
  bind 127.0.0.1:18444
  tcp-request inspect-delay 3s
  acl pingap_sni req.ssl_sni -i {host}
  tcp-request content reject unless pingap_sni
  use_backend pingap if pingap_sni
backend pingap
  server pingap 127.0.0.1:{pingap_target}
""")
    run("haproxy", "-c", "-f", str(root / "haproxy.cfg"))
    ingress = stack.enter_context(service("haproxy", "-db", "-f", str(root / "haproxy.cfg")))
    ready(ingress, lambda: tls_request(18444, host), "HAProxy passthrough")

    secret = secrets.token_urlsafe(24)
    Path("admin").write_text(secret)
    admin = stack.enter_context(service(f["admin"], env=os.environ | shared | f["adminEnv"] | {
        "CREDENTIALS_DIRECTORY": str(root), "TOKIO_WORKER_THREADS": "1",
    }, stop=signal.SIGINT))
    addr, path = f["adminEnv"]["PINGAP_ADMIN_ADDR"].split("/", 1)
    path = f"/{path}/api/configs/toml"
    ready(admin, lambda: get(addr, path)[0] == 401, "admin authentication")
    stamp = int(time.time())
    signature = hashlib.sha256(f"i:{secret}:{stamp}".encode()).hexdigest()
    status, _, body = get(addr, path, headers={"Authorization": f"{signature}:{stamp}"})
    assert status == 200 and host.encode() in body and b"sni_routes" in body

    routes = cfg["streams"]["cdn"]["sni_routes"]
    routes["changed.invalid"] = routes.pop(host)
    Path("settings.toml").write_text(tomli_w.dumps(cfg))
    run(*publish)
    assert "online edit" not in run(*edge, "get", basic, "--print-value-only").stdout
    ready(pingap, lambda: tls_request(port, "changed.invalid"), "SNI hot reload")
    rejected(port, host)
    gateway.terminate()
    gateway.wait(timeout=3)
    # A change while disconnected must not affect new connections until the watch resumes.
    routes[host] = routes.pop("changed.invalid")
    Path("settings.toml").write_text(tomli_w.dumps(cfg))
    run(*publish)
    assert tls_request(port, "changed.invalid"), "data plane failed after gateway shutdown"
    rejected(port, host)
    stack.enter_context(nginx("gateway", f["gateway"], gateway_config))
    ready(ingress, lambda: tls_request(18444, host), "missed update after gateway recovery")
    rejected(port, "changed.invalid")
    print("PASS: HAProxy passthrough, authenticated admin config, hot reload, gateway outage and recovery")


if __name__ == "__main__":
    assert {name for _, name in socket.if_nameindex()} == {"lo"}, "requires an isolated network namespace"
    os.umask(0o077)
    fixture = json.loads(Path(sys.argv[1]).read_text())
    with tempfile.TemporaryDirectory() as directory, ExitStack() as stack:
        os.chdir(directory)
        exercise(fixture, stack)
