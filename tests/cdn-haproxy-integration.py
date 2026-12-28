#!/usr/bin/env python3
"""Exercise HAProxy SNI maps and Runtime API in a loopback-only namespace."""

from contextlib import contextmanager
import http.client
import importlib.util
import ipaddress
import json
import os
from pathlib import Path
import signal
import socket
import ssl
import subprocess
import tempfile
import threading
import time


def load_module(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def run(*args, check=True):
    result = subprocess.run(args, check=False, capture_output=True, text=True, timeout=10)
    if check and result.returncode:
        raise RuntimeError(f"{args[0]} failed: {result.stderr}")
    return result


@contextmanager
def process(*args, **kwargs):
    proc = subprocess.Popen(args, **kwargs)
    try:
        yield proc
    finally:
        if proc.poll() is None:
            proc.send_signal(signal.SIGTERM)
            try:
                proc.wait(timeout=3)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait(timeout=2)


class Origin:
    def __init__(self, port, context):
        self.context = context
        self.listener = socket.socket()
        self.listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.listener.bind(("127.0.0.1", port))
        self.listener.listen(16)
        self.stop = threading.Event()
        self.proxy_sources = []
        self.thread = threading.Thread(target=self.run, daemon=True)

    def __enter__(self):
        self.thread.start()
        return self

    def __exit__(self, *_):
        self.stop.set()
        try:
            self.listener.shutdown(socket.SHUT_RDWR)
        except OSError:
            pass
        self.listener.close()
        self.thread.join(timeout=2)

    def run(self):
        while not self.stop.is_set():
            try:
                raw, _ = self.listener.accept()
            except OSError:
                return
            threading.Thread(target=self.handle, args=(raw,), daemon=True).start()

    def handle(self, raw):
        try:
            raw.settimeout(2)
            prefix = bytearray()
            while len(prefix) < 16:
                part = raw.recv(16 - len(prefix))
                if not part:
                    break
                prefix.extend(part)
            if len(prefix) == 16 and prefix.startswith(b"\r\n\r\n\0\r\nQUIT\n"):
                size = int.from_bytes(prefix[14:16], "big")
                address = bytearray()
                while len(address) < size:
                    part = raw.recv(size - len(address))
                    if not part:
                        break
                    address.extend(part)
                if prefix[13] == 0x11 and len(address) >= 12:
                    source = socket.inet_ntop(socket.AF_INET, address[:4])
                    self.proxy_sources.append(str(ipaddress.ip_address(source)))
                elif prefix[13] == 0x21 and len(address) >= 36:
                    source = ipaddress.ip_address(socket.inet_ntop(socket.AF_INET6, address[:16]))
                    self.proxy_sources.append(str(source.ipv4_mapped or source))
            else:
                raise AssertionError("missing PROXY protocol v2 preface")
            with self.context.wrap_socket(raw, server_side=True) as conn:
                conn.settimeout(2)
                conn.recv(4096)
                conn.sendall(b"HTTP/1.1 200 OK\r\nContent-Length: 10\r\nConnection: close\r\n\r\norigin-ok\n")
        except (OSError, ssl.SSLError):
            raw.close()


def certificates(root):
    run("openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2",
        "-subj", "/CN=cdn-test", "-keyout", str(root / "origin.key"), "-out", str(root / "origin.pem"),
        "-addext", "subjectAltName=DNS:example.test,DNS:new.example.test")
    run("openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256", "-nodes", "-days", "2",
        "-subj", "/CN=CDN test CA", "-keyout", str(root / "ca.key"), "-out", str(root / "ca.pem"),
        "-addext", "basicConstraints=critical,CA:TRUE", "-addext", "keyUsage=critical,keyCertSign,cRLSign")
    for name, usage, san in (
        ("gateway", "serverAuth", "IP:127.0.0.1"),
        ("client", "clientAuth", "DNS:edge.invalid"),
    ):
        extensions = root / f"{name}.ext"
        extensions.write_text(
            f"basicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage={usage}\nsubjectAltName={san}\n",
            encoding="ascii",
        )
        run("openssl", "req", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256", "-nodes",
            "-subj", f"/CN={name}", "-keyout", str(root / f"{name}.key"), "-out", str(root / f"{name}.csr"))
        run("openssl", "x509", "-req", "-in", str(root / f"{name}.csr"), "-CA", str(root / "ca.pem"),
            "-CAkey", str(root / "ca.key"), "-CAcreateserial", "-days", "2", "-extfile", str(extensions),
            "-out", str(root / f"{name}.pem"))


def nginx_gateway(root, gateway_config):
    for name in ("client", "proxy", "fastcgi", "uwsgi", "scgi"):
        (root / name).mkdir()
    conf = root / "gateway.conf"
    conf.write_text(f"""daemon off;
master_process off;
pid {root}/gateway.pid;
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
    listen 127.0.0.1:12379 ssl;
    http2 on;
    ssl_certificate {root}/gateway.pem;
    ssl_certificate_key {root}/gateway.key;
    {gateway_config}
  }}
}}
""", encoding="utf-8")
    return conf


def admin(socket_path, command):
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as sock:
        sock.settimeout(2)
        sock.connect(socket_path)
        sock.sendall((command + "\n").encode())
        return sock.recv(4096).decode(errors="replace")


def haproxy_ready(proc, socket_path):
    try:
        return proc.poll() is None and "Name: HAProxy" in admin(str(socket_path), "show info")
    except OSError:
        return False


def tls_request(port, host, address="127.0.0.1"):
    context = ssl._create_unverified_context()
    with socket.create_connection((address, port), timeout=2) as raw:
        with context.wrap_socket(raw, server_hostname=host) as tls:
            tls.sendall(f"GET /health HTTP/1.1\r\nHost: {host}\r\nConnection: close\r\n\r\n".encode())
            with http.client.HTTPResponse(tls) as response:
                response.begin()
                return response.status, response.read()


def rejected(port, host=None):
    context = ssl._create_unverified_context()
    with socket.create_connection(("127.0.0.1", port), timeout=2) as raw:
        try:
            with context.wrap_socket(raw, server_hostname=host):
                raise AssertionError("unexpected TLS handshake")
        except (ConnectionResetError, ConnectionRefusedError, ssl.SSLEOFError, ssl.SSLError):
            pass


def http_request(port, host):
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
    try:
        conn.request("GET", "/x?a=1", headers={"Host": host})
        with conn.getresponse() as response:
            return response.status, response.getheader("Location"), response.read()
    finally:
        conn.close()


def wait_for(probe, label):
    deadline = time.monotonic() + 8
    error = None
    while time.monotonic() < deadline:
        try:
            if probe():
                return
        except (OSError, http.client.HTTPException) as exc:
            error = exc
        time.sleep(0.1)
    raise AssertionError(f"timed out waiting for {label}: {error}")


def main():
    assert {name for _, name in socket.if_nameindex()} == {"lo"}, "requires an isolated network namespace"
    haproxy = os.environ["CDN_HAPROXY"]
    source = Path(os.environ["CDN_SCRIPTS"])
    sync = load_module("cdn_sync", source / "sync.py")
    publish = load_module("cdn_publish", source / "publish.py")
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        certificates(root)
        (root / "haproxy.pem").write_bytes(
            (root / "origin.pem").read_bytes() + (root / "origin.key").read_bytes()
        )
        tls_context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        tls_context.load_cert_chain(root / "origin.pem", root / "origin.key")
        map_path = root / "routes.map"
        map_path.touch(mode=0o600)
        socket_path = root / "admin.sock"
        config = root / "haproxy.cfg"
        template = Path(os.environ["CDN_CONFIG"]).read_text(encoding="ascii")
        config.write_text(
            template.replace("/var/lib/cdn-haproxy/routes.map", str(map_path)).replace(
                "/run/haproxy/haproxy.sock", str(socket_path)
            ).replace("/var/lib/acme/main/haproxy.pem", str(root / "haproxy.pem")),
            encoding="ascii",
        )
        config_data = {
            "nodes": ["hkg0", "lax0", "sjc0", "sjc1"],
            "upstreams": {"fra0": {"ipv4": "127.0.0.1", "ipv6": None, "port": 24444, "check_seconds": 15}},
            "sni": {"example.test": {"upstream": "fra0", "enabled": True, "maintenance": False}},
        }

        api = "127.0.0.1:23791"
        runtime_config = {
            "upstreams": config_data["upstreams"],
            "nodes": config_data["nodes"],
            "endpoint": "https://127.0.0.1:12379",
            "ca": str(root / "ca.pem"),
            "cert": str(root / "client.pem"),
            "key": str(root / "client.key"),
            "map": str(map_path),
            "socket": str(socket_path),
            "snapshot": str(root / "routes.snapshot.json"),
            "heartbeat": str(root / "heartbeat.prom"),
        }
        etcd_peer = "http://127.0.0.1:23891"
        with process(
                "etcd", "--name=test", f"--data-dir={root / 'etcd'}", "--log-level=error",
                f"--listen-client-urls=http://{api}", f"--advertise-client-urls=http://{api}",
                f"--listen-peer-urls={etcd_peer}", f"--initial-advertise-peer-urls={etcd_peer}",
                f"--initial-cluster=test={etcd_peer}",
        ) as etcd:
            def etcd_ready():
                try:
                    conn = http.client.HTTPConnection(api, timeout=1)
                    conn.request("GET", "/health")
                    with conn.getresponse() as response:
                        return response.status == 200
                except OSError:
                    return False

            wait_for(etcd_ready, "etcd")
            gateway_template = Path(os.environ["CDN_GATEWAY"]).read_text(encoding="utf-8")
            gateway_config = gateway_template.replace("@CA@", str(root / "ca.pem"))
            nginx_config = nginx_gateway(root, gateway_config)
            with process("nginx", "-e", "stderr", "-p", f"{root}/", "-c", str(nginx_config)) as gateway:
                anonymous = ["etcdctl", "--endpoints=https://127.0.0.1:12379", f"--cacert={root / 'ca.pem'}", "--command-timeout=3s"]
                client = anonymous + [f"--cert={root / 'client.pem'}", f"--key={root / 'client.key'}"]
                wait_for(lambda: gateway.poll() is None and Path(root / "gateway.pid").exists(), "mTLS gateway")
                assert run(*anonymous, "get", "/cdn/", "--prefix", check=False).returncode != 0
                assert run(*client, "get", "/cdn/", "--prefix").returncode == 0
                assert run(*client, "put", "/cdn/forbidden", "value", check=False).returncode != 0
                release_file = root / "release.json"
                release_file.write_text(json.dumps(config_data), encoding="utf-8")
                publish.publish(api, release_file)
                run("haproxy", "-c", "-f", str(config))
                with Origin(24444, tls_context) as origin:
                    with process(haproxy, "-db", "-f", str(config)) as proxy:
                        wait_for(lambda: haproxy_ready(proxy, socket_path), "HAProxy")
                        revision, count = sync.reconcile(runtime_config)
                        assert revision >= 1 and count == 1
                        assert map_path.read_text(encoding="ascii") == "example.test cdn_fra0\n"
                        assert tls_request(24443, "example.test") == (200, b"origin-ok\n")
                        assert tls_request(24443, "example.test", "::1") == (200, b"origin-ok\n")
                        rejected(24443, "unknown.test")
                        rejected(24443)
                        assert http_request(20080, "example.test")[:2] == (301, "https://example.test/x?a=1")
                        assert http_request(20080, "unknown.test")[0] == 403
                        pid = proxy.pid
                        session = socket.create_connection(("127.0.0.1", 24443), timeout=2)
                        tls = ssl._create_unverified_context().wrap_socket(session, server_hostname="example.test")
                        config_data["sni"] = {"new.example.test": {"upstream": "fra0", "enabled": True, "maintenance": False}}
                        release_file.write_text(json.dumps(config_data), encoding="utf-8")
                        publish.publish(api, release_file)
                        sync.reconcile(runtime_config)
                        assert proxy.pid == pid
                        assert tls_request(24443, "new.example.test") == (200, b"origin-ok\n")
                        rejected(24443, "example.test")
                        tls.sendall(b"GET /health HTTP/1.1\r\nHost: example.test\r\nConnection: close\r\n\r\n")
                        with http.client.HTTPResponse(tls) as response:
                            response.begin()
                            assert response.status == 200 and response.read() == b"origin-ok\n"
                        tls.close()
                        run("etcdctl", f"--endpoints=http://{api}", "put", "/cdn/nodes/hkg0/state", "drain")
                        publish.publish(api, release_file, force=True)
                        state = run("etcdctl", f"--endpoints=http://{api}", "get", "/cdn/nodes/hkg0/state", "--print-value-only")
                        assert state.stdout.strip() == "drain"
                        assert "127.0.0.1" in origin.proxy_sources
                        status = admin(str(socket_path), "show info")
                        assert "Name: HAProxy" in status and f"Pid: {pid}" in status
                        metrics = http.client.HTTPConnection("127.0.0.1", 29132, timeout=2)
                        metrics.request("GET", "/metrics")
                        with metrics.getresponse() as response:
                            assert response.status == 200 and b"haproxy" in response.read().lower()
                    etcd.terminate()
                    etcd.wait(timeout=5)
                    with process(haproxy, "-db", "-f", str(config)) as recovered:
                        wait_for(lambda: haproxy_ready(recovered, socket_path), "offline map recovery")
                        assert tls_request(24443, "new.example.test") == (200, b"origin-ok\n")
        print("PASS: production HAProxy config, sync Runtime API, durable offline map, SNI/HTTP denial, PROXY v2, PID stability and metrics")


if __name__ == "__main__":
    main()
