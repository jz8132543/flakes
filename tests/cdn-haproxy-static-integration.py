#!/usr/bin/env python3
"""Verify static HAProxy SNI routing and PROXY v2 forwarding."""

from __future__ import annotations

import http.client
import os
from pathlib import Path
import signal
import socket
import ssl
import subprocess
import tempfile
import threading
import time


def run(*args: str) -> None:
    result = subprocess.run(args, check=False, capture_output=True, text=True, timeout=10)
    if result.returncode:
        raise AssertionError(f"command failed: {args[0]}: {result.stderr}")


class Origin:
    def __init__(self, port: int, cert: Path, key: Path):
        self.listener = socket.socket()
        self.listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.listener.bind(("127.0.0.1", port))
        self.listener.listen(8)
        self.context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        self.context.load_cert_chain(cert, key)
        self.sources: list[str] = []
        self.stop = threading.Event()
        self.thread = threading.Thread(target=self._accept, daemon=True)

    def __enter__(self) -> "Origin":
        self.thread.start()
        return self

    def __exit__(self, *_: object) -> None:
        self.stop.set()
        self.listener.close()
        self.thread.join(timeout=2)

    def _accept(self) -> None:
        while not self.stop.is_set():
            try:
                raw, _ = self.listener.accept()
            except OSError:
                return
            threading.Thread(target=self._handle, args=(raw,), daemon=True).start()

    def _handle(self, raw: socket.socket) -> None:
        try:
            raw.settimeout(2)
            prefix = bytearray()
            while len(prefix) < 16:
                part = raw.recv(16 - len(prefix))
                if not part:
                    return
                prefix.extend(part)
            if not prefix.startswith(b"\r\n\r\n\0\r\nQUIT\n"):
                return
            size = int.from_bytes(prefix[14:16], "big")
            address = bytearray()
            while len(address) < size:
                part = raw.recv(size - len(address))
                if not part:
                    return
                address.extend(part)
            if prefix[13] == 0x11 and len(address) >= 12:
                self.sources.append(socket.inet_ntop(socket.AF_INET, address[:4]))
            elif prefix[13] == 0x21 and len(address) >= 36:
                self.sources.append(socket.inet_ntop(socket.AF_INET6, address[:16]))
            else:
                return
            with self.context.wrap_socket(raw, server_side=True) as conn:
                conn.settimeout(2)
                conn.recv(4096)
                conn.sendall(b"HTTP/1.1 200 OK\r\nContent-Length: 6\r\nConnection: close\r\n\r\norigin")
        except (OSError, ssl.SSLError):
            raw.close()


def wait_for(predicate, message: str) -> None:
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        if predicate():
            return
        time.sleep(0.05)
    raise AssertionError(message)


def tls_request(port: int, host: str) -> tuple[int, bytes]:
    context = ssl._create_unverified_context()
    with socket.create_connection(("127.0.0.1", port), timeout=2) as raw:
        with context.wrap_socket(raw, server_hostname=host) as tls:
            tls.sendall(f"GET /health HTTP/1.1\r\nHost: {host}\r\nConnection: close\r\n\r\n".encode())
            with http.client.HTTPResponse(tls) as response:
                response.begin()
                return response.status, response.read()


def main() -> None:
    haproxy = os.environ["CDN_HAPROXY"]
    with tempfile.TemporaryDirectory(prefix="cdn-haproxy-static-") as directory:
        root = Path(directory)
        cert = root / "origin.pem"
        key = root / "origin.key"
        run(
            os.environ["OPENSSL"],
            "req",
            "-x509",
            "-newkey",
            "rsa:2048",
            "-nodes",
            "-days",
            "1",
            "-subj",
            "/CN=m.dora.im",
            "-addext",
            "subjectAltName=DNS:m.dora.im",
            "-keyout",
            str(key),
            "-out",
            str(cert),
        )
        route_map = root / "routes.map"
        route_map.write_text("m.dora.im cdn_fra0\n", encoding="ascii")
        config = root / "haproxy.cfg"
        origin_port = 18444
        ingress_port = 18443
        config.write_text(
            "global\n"
            f"  stats socket {root / 'admin.sock'} mode 600 level admin\n"
            "defaults\n"
            "  mode tcp\n"
            "  timeout connect 2s\n"
            "  timeout client 5s\n"
            "  timeout server 5s\n"
            "resolvers cdn_dns\n"
            "  nameserver local 127.0.0.1:53\n"
            "  resolve_retries 3\n"
            "  timeout resolve 1s\n"
            "  timeout retry 1s\n"
            "  hold valid 60s\n"
            "  hold obsolete 24h\n"
            "frontend ingress\n"
            f"  bind 127.0.0.1:{ingress_port}\n"
            "  option splice-auto\n"
            "  tcp-request inspect-delay 3s\n"
            f"  tcp-request content reject if {{ req.ssl_hello_type 1 }} !{{ req.ssl_sni,lower,map_str({route_map}) -m found }}\n"
            f"  use_backend %[req.ssl_sni,lower,map_str({route_map})] if {{ req.ssl_hello_type 1 }} {{ req.ssl_sni,lower,map_str({route_map}) -m found }}\n"
            "backend cdn_fra0\n"
            "  option splice-auto\n"
            "  default-server check inter 1s fall 2 rise 2 send-proxy-v2 check-send-proxy resolvers cdn_dns init-addr last,libc,none\n"
            f"  server origin4 localhost:{origin_port} resolve-prefer ipv4\n",
            encoding="ascii",
        )
        run(haproxy, "-c", "-f", str(config))
        with Origin(origin_port, cert, key) as origin:
            process = subprocess.Popen(
                [haproxy, "-db", "-f", str(config)],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            try:
                wait_for(
                    lambda: Path(root / "admin.sock").exists(),
                    "HAProxy did not create its admin socket",
                )
                status, body = tls_request(ingress_port, "m.dora.im")
                if status != 200 or body != b"origin":
                    raise AssertionError(f"valid SNI did not reach the origin: {status}, {body!r}")
                wait_for(lambda: origin.sources != [], "origin received no PROXY v2 source address")
                if origin.sources[-1] != "127.0.0.1":
                    raise AssertionError(f"unexpected PROXY v2 source: {origin.sources[-1]}")
                context = ssl._create_unverified_context()
                with socket.create_connection(("127.0.0.1", ingress_port), timeout=2) as raw:
                    try:
                        context.wrap_socket(raw, server_hostname="unknown.dora.im")
                    except (ConnectionResetError, ssl.SSLError, OSError):
                        pass
                    else:
                        raise AssertionError("unknown SNI completed a TLS handshake")
            finally:
                process.send_signal(signal.SIGTERM)
                process.wait(timeout=5)


if __name__ == "__main__":
    main()
