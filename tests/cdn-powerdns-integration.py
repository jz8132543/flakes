#!/usr/bin/env python3
"""Exercise PowerDNS Lua health selection and origin fallback on loopback."""

from __future__ import annotations

import json
import os
from pathlib import Path
import signal
import socket
import subprocess
import sys
import tempfile
import time


SERVER = r"""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import sys

address, port, state, kind = sys.argv[1:]

class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        healthy = kind == "origin" or Path(state).read_text().strip() == "up"
        body = b"ok" if healthy else b"down"
        self.send_response(200 if healthy else 500)
        self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_):
        pass

ThreadingHTTPServer((address, int(port)), Handler).serve_forever()
"""


def start_server(address: str, port: int, state: Path, kind: str) -> subprocess.Popen:
    process = subprocess.Popen(
        [sys.executable, "-B", "-c", SERVER, address, str(port), str(state), kind],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        if process.poll() is not None:
            raise AssertionError(f"health endpoint {address} exited during startup")
        try:
            with socket.create_connection((address, port), timeout=0.1):
                return process
        except OSError:
            time.sleep(0.05)
    process.terminate()
    raise AssertionError(f"health endpoint {address} did not start")


def query(dig: str, port: int, name: str, record_type: str = "A") -> set[str]:
    result = subprocess.run(
        [dig, "@127.0.0.1", "-p", str(port), name, record_type, "+short", "+time=1", "+tries=1"],
        check=False,
        capture_output=True,
        text=True,
        timeout=3,
    )
    if result.returncode:
        raise AssertionError(f"dig failed for {name}: {result.stderr}")
    return {line.strip() for line in result.stdout.splitlines() if line.strip()}


def wait_for(dig: str, dns_port: int, name: str, expected: set[str], absent: set[str]) -> None:
    deadline = time.monotonic() + 10
    last = set()
    while time.monotonic() < deadline:
        last = query(dig, dns_port, name)
        if expected <= last and not (absent & last):
            return
        time.sleep(0.2)
    detail = subprocess.run(
        [
            dig,
            "@127.0.0.1",
            "-p",
            str(dns_port),
            name,
            "A",
            "+comments",
            "+answer",
            "+authority",
            "+time=1",
            "+tries=1",
        ],
        check=False,
        capture_output=True,
        text=True,
        timeout=3,
    )
    raise AssertionError(
        f"{name} answer {sorted(last)} missed expected {expected}, absent {absent}:\n{detail.stdout}"
    )


def main() -> None:
    pdns_server = os.environ["PDNS_SERVER"]
    dig = os.environ["DIG"]
    with tempfile.TemporaryDirectory(prefix="cdn-powerdns-test-") as directory:
        root = Path(directory)
        generated_zone = Path(os.environ["CDN_ZONE"])
        generated_port = 15352
        generated_named = root / "generated-named.conf"
        generated_named.write_text(
            f'zone "cdn.dora.im" {{ type master; file "{generated_zone}"; }};\n',
            encoding="ascii",
        )
        generated_config = root / "generated-pdns"
        generated_config.mkdir()
        generated_sockets = root / "generated-sockets"
        generated_sockets.mkdir()
        (generated_config / "pdns.conf").write_text(
            "launch=bind\n"
            f"bind-config={generated_named}\n"
            f"socket-dir={generated_sockets}\n"
            "local-address=127.0.0.1\n"
            f"local-port={generated_port}\n"
            "enable-lua-records=yes\n"
            "lua-health-checks-interval=1\n"
            "cache-ttl=0\n"
            "query-cache-ttl=0\n"
            "resolver=127.0.0.1:9\n"
            "webserver=no\n"
            "loglevel=4\n",
            encoding="ascii",
        )
        generated = subprocess.Popen(
            [
                pdns_server,
                f"--config-dir={generated_config}",
                "--guardian=no",
                "--daemon=no",
                "--disable-syslog",
                "--log-timestamp=no",
                "--write-pid=no",
            ],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        try:
            deadline = time.monotonic() + 10
            while time.monotonic() < deadline:
                if generated.poll() is not None:
                    stdout, stderr = generated.communicate(timeout=1)
                    raise AssertionError(
                        "pdns_server rejected the generated CDN zone: "
                        f"{stdout.strip()} {stderr.strip()}"
                    )
                try:
                    with socket.create_connection(("127.0.0.1", generated_port), timeout=0.1):
                        break
                except OSError:
                    time.sleep(0.05)
            else:
                raise AssertionError("PowerDNS did not open a listener for the generated zone")
            origin = os.environ["CDN_ORIGIN"]
            answer = query(dig, generated_port, "pool.cdn.dora.im")
            expected = set(os.environ["CDN_EXPECTED_IPS"].split())
            if not answer or not answer <= expected:
                raise AssertionError(f"generated weighted pool returned an unexpected answer: {answer}")
            alias = query(dig, generated_port, f"{os.environ['CDN_EXPECTED_CONTROL_ALIAS']}.cdn.dora.im")
            if alias != {origin}:
                raise AssertionError(f"generated control alias returned an unexpected address: {alias}")
        finally:
            generated.send_signal(signal.SIGTERM)
            generated.wait(timeout=5)

        config_dir = root / "pdns"
        config_dir.mkdir()
        sockets = root / "sockets"
        sockets.mkdir()
        state = root / "edge-state"
        state.write_text("up", encoding="ascii")
        dns_port = 15353
        health_port = 18080
        zone = root / "example.test.zone"
        lua = (
            "ifurlup('http://127.0.0.1:18080/_cdn_healthz', "
            "{{'127.0.0.2', '127.0.0.3'}, {'127.0.0.4'}}, "
            "{interval=1, timeout=1, minimumFailures=2, "
            "stringmatch='ok', headers={Host='m.example.test'}, "
            "selector='all'})"
        )
        zone.write_text(
            "$ORIGIN example.test.\n"
            "$TTL 2\n"
            "@ 2 IN SOA ns.example.test. hostmaster.example.test. (1 60 30 300 2)\n"
            "@ 2 IN NS ns.example.test.\n"
            "ns 2 IN A 127.0.0.1\n"
            f"pool 2 IN LUA A {json.dumps(lua)}\n"
            "m 2 IN CNAME pool.example.test.\n"
            "chat 2 IN A 127.0.0.4\n",
            encoding="ascii",
        )
        named = root / "named.conf"
        named.write_text(
            f'zone "example.test" {{ type master; file "{zone}"; }};\n', encoding="ascii"
        )
        (config_dir / "pdns.conf").write_text(
            "launch=bind\n"
            f"bind-config={named}\n"
            f"socket-dir={sockets}\n"
            "local-address=127.0.0.1\n"
            f"local-port={dns_port}\n"
            "enable-lua-records=yes\n"
            "lua-health-checks-interval=1\n"
            "cache-ttl=0\n"
            "query-cache-ttl=0\n"
            "webserver=no\n"
            "loglevel=9\n",
            encoding="ascii",
        )
        endpoints = [
            start_server("127.0.0.2", health_port, state, "edge"),
            start_server("127.0.0.3", health_port, state, "edge"),
            start_server("127.0.0.4", health_port, state, "origin"),
        ]
        pdns = subprocess.Popen(
            [
                pdns_server,
                f"--config-dir={config_dir}",
                "--guardian=no",
                "--daemon=no",
                "--disable-syslog",
                "--log-timestamp=no",
                "--write-pid=no",
            ],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        try:
            deadline = time.monotonic() + 10
            while time.monotonic() < deadline:
                if pdns.poll() is not None:
                    raise AssertionError("pdns_server exited during startup")
                try:
                    with socket.create_connection(("127.0.0.1", dns_port), timeout=0.1):
                        break
                except OSError:
                    time.sleep(0.05)
            else:
                raise AssertionError("pdns_server did not open its DNS listener")

            try:
                wait_for(dig, dns_port, "pool.example.test", {"127.0.0.2", "127.0.0.3"}, {"127.0.0.4"})
            except AssertionError as exc:
                pdns.send_signal(signal.SIGTERM)
                _, stderr = pdns.communicate(timeout=5)
                raise AssertionError(f"{exc}\nPowerDNS log:\n{stderr}") from exc
            if query(dig, dns_port, "chat.example.test") != {"127.0.0.4"}:
                raise AssertionError("origin-only service did not remain on the origin")

            state.write_text("down", encoding="ascii")
            wait_for(dig, dns_port, "pool.example.test", {"127.0.0.4"}, {"127.0.0.2", "127.0.0.3"})
        finally:
            if pdns.poll() is None:
                pdns.send_signal(signal.SIGTERM)
            pdns.wait(timeout=5)
            for process in endpoints:
                process.terminate()
            for process in endpoints:
                process.wait(timeout=3)


if __name__ == "__main__":
    main()
