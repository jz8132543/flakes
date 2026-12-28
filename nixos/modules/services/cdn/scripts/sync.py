#!/usr/bin/env python3
"""Reconcile the read-only etcd CDN view with HAProxy without reloads."""

import base64
import hashlib
import json
import os
from pathlib import Path
import re
import select
import socket
import subprocess
import sys
import tempfile
import time


DOMAIN = re.compile(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+\Z")
STATE = {"active", "drain", "disabled"}
MARKER = "/cdn/releases/current"
FORCE = "/cdn/force_origin"


def decode(value):
    return base64.b64decode(value, validate=True).decode()


def encode(value):
    return json.dumps(value, sort_keys=True, separators=(",", ":"))


def command(config, *args):
    result = [
        "etcdctl",
        f"--endpoints={config['endpoint']}",
        "--dial-timeout=5s",
        "--command-timeout=10s",
    ]
    if config.get("cert"):
        result.append(f"--cert={config['cert']}")
    if config.get("key"):
        result.append(f"--key={config['key']}")
    if config.get("ca"):
        result.append(f"--cacert={config['ca']}")
    return result + list(args)


def read_snapshot(config):
    result = subprocess.run(
        command(config, "get", "/cdn/", "--prefix", "-w", "json"),
        check=True,
        capture_output=True,
        text=True,
        timeout=15,
    )
    payload = json.loads(result.stdout or "{}")
    header = payload.get("header", {})
    if payload.get("more") or not isinstance(header, dict):
        raise ValueError("incomplete etcd range")
    revision = int(header.get("revision", 0))
    if revision < 1:
        raise ValueError("missing etcd revision")
    values = {}
    versions = {}
    for item in payload.get("kvs", []):
        key = decode(item["key"])
        value = decode(item.get("value", ""))
        if not key.startswith("/cdn/"):
            raise ValueError("etcd returned an out-of-scope key")
        values[key] = value
        versions[key] = int(item.get("mod_revision", 0))
    return values, versions, revision


def atomic_write(target, data, mode=0o600):
    target = Path(target)
    target.parent.mkdir(parents=True, exist_ok=True)
    fd, name = tempfile.mkstemp(prefix=f".{target.name}.", dir=target.parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as output:
            output.write(data)
            os.fchmod(output.fileno(), mode)
            output.flush()
            os.fsync(output.fileno())
        os.replace(name, target)
        directory = os.open(target.parent, os.O_DIRECTORY)
        try:
            os.fsync(directory)
        finally:
            os.close(directory)
    finally:
        Path(name).unlink(missing_ok=True)


def release(values, config):
    """Validate the publication marker and return the active route map."""
    try:
        marker = json.loads(values[MARKER])
        keys = marker["keys"]
        digest = marker["digest"]
        schema = marker["schema"]
    except (KeyError, TypeError, ValueError):
        raise ValueError("missing or malformed release marker") from None
    if schema != 1 or not isinstance(keys, list) or not isinstance(digest, str):
        raise ValueError("invalid release marker")
    expected_state_keys = {f"/cdn/nodes/{node}/state" for node in config.get("nodes", [])}
    if len(keys) != len(set(keys)) or any(
        not isinstance(key, str)
        or not key.startswith(("/cdn/sni/", "/cdn/upstreams/", "/cdn/nodes/"))
        or (key.startswith("/cdn/nodes/") and key not in expected_state_keys)
        for key in keys
    ):
        raise ValueError("invalid release keys")
    raw = {"nodes": list(config.get("nodes", [])), "sni": {}, "upstreams": {}}
    for key in keys:
        if key not in values:
            raise ValueError("release key missing")
        if key.startswith("/cdn/nodes/"):
            continue
        prefix = "/cdn/sni/" if key.startswith("/cdn/sni/") else "/cdn/upstreams/"
        name = key[len(prefix) :]
        if not name or name in raw["sni" if prefix == "/cdn/sni/" else "upstreams"]:
            raise ValueError("duplicate release key")
        try:
            item = json.loads(values[key])
        except ValueError:
            raise ValueError("release record is not JSON") from None
        raw["sni" if prefix == "/cdn/sni/" else "upstreams"][name] = item
    expected_keys = {
        *[f"/cdn/sni/{name}" for name in raw["sni"]],
        *[f"/cdn/upstreams/{name}" for name in raw["upstreams"]],
        *expected_state_keys,
    }
    if set(keys) != expected_keys:
        raise ValueError("release marker key set mismatch")
    # The marker digest covers the declarative release, excluding operational state.
    expected = hashlib.sha256(encode(raw).encode()).hexdigest()
    if digest != expected:
        raise ValueError("release digest mismatch")
    if set(raw["upstreams"]) != set(config["upstreams"]):
        raise ValueError("release upstream set differs from Nix configuration")
    for name, expected_upstream in config["upstreams"].items():
        if raw["upstreams"][name] != expected_upstream:
            raise ValueError("release upstream differs from Nix configuration")
    routes = {}
    for domain, item in raw["sni"].items():
        if not DOMAIN.fullmatch(domain) or not isinstance(item, dict):
            raise ValueError("invalid route domain")
        if set(item) != {"upstream", "enabled", "maintenance"}:
            raise ValueError("invalid route record")
        if item["upstream"] not in raw["upstreams"] or type(item["enabled"]) is not bool or type(item["maintenance"]) is not bool:
            raise ValueError("invalid route record")
        if item["enabled"] and not item["maintenance"]:
            routes[domain] = f"cdn_{item['upstream']}"
    return routes


def route_map(values, config):
    routes = release(values, config)
    for node in config.get("nodes", []):
        value = values.get(f"/cdn/nodes/{node}/state", "active")
        if value not in STATE:
            raise ValueError("invalid node state")
    force = values.get(FORCE, "false")
    if force not in ("true", "false"):
        raise ValueError("invalid force-origin state")
    return routes


def read_admin(path, text):
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as sock:
        sock.settimeout(3)
        sock.connect(path)
        sock.sendall((text + "\n").encode())
        sock.shutdown(socket.SHUT_WR)
        chunks = []
        while True:
            chunk = sock.recv(65536)
            if not chunk:
                break
            chunks.append(chunk)
        return b"".join(chunks).decode(errors="replace")


def runtime(config, routes):
    path = config["socket"]
    deadline = time.monotonic() + 10
    last_error = ""
    while time.monotonic() < deadline:
        try:
            response = read_admin(path, f"prepare map {config['map']}")
            match = re.search(r"version created:\s*(\d+)", response, re.I)
            if not match:
                raise RuntimeError(response.strip() or "prepare map returned no version")
            version = match.group(1)
            for domain, backend in sorted(routes.items()):
                response = read_admin(path, f"add map @{version} {config['map']} {domain} {backend}")
                if re.search(r"\b(error|failed|unknown)\b", response, re.I):
                    raise RuntimeError(response.strip())
            response = read_admin(path, f"commit map @{version} {config['map']}")
            if re.search(r"\b(error|failed|unknown)\b", response, re.I):
                raise RuntimeError(response.strip())
            shown = read_admin(path, f"show map {config['map']}")
            for domain, backend in routes.items():
                if not any(domain in line and backend in line for line in shown.splitlines()):
                    raise RuntimeError(f"runtime map missing {domain}")
            if any(domain not in shown for domain in routes):
                raise RuntimeError("runtime map verification failed")
            return
        except (OSError, RuntimeError) as exc:
            last_error = str(exc)
            time.sleep(0.25)
    raise RuntimeError(f"HAProxy admin socket unavailable: {last_error}")


def snapshot(config, values, revision, routes):
    target = Path(config.get("snapshot", "/var/lib/cdn-haproxy/routes.snapshot.json"))
    map_target = Path(config["map"])
    map_data = "".join(f"{domain} {backend}\n" for domain, backend in sorted(routes.items()))
    data = encode({"revision": revision, "values": values}) + "\n"
    atomic_write(map_target, map_data)
    atomic_write(target, data)


def heartbeat(config, revision=0, routes=0, connected=0, success=0):
    target = Path(config.get("heartbeat", "/run/cdn-sync/heartbeat.prom"))
    now = time.time()
    atomic_write(
        target,
        f"cdn_sync_revision {revision}\ncdn_sync_routes {routes}\n"
        f"cdn_sync_connected {connected}\ncdn_sync_reconcile_success {success}\n"
        f"cdn_sync_heartbeat {now:.3f}\n",
        mode=0o644,
    )


def reconcile(config):
    values, _versions, revision = read_snapshot(config)
    routes = route_map(values, config)
    # The map is persisted before Runtime API mutation. If HAProxy is down, the
    # next start still receives exactly the last fully validated release.
    snapshot(config, values, revision, routes)
    runtime(config, routes)
    heartbeat(config, revision, len(routes), connected=1, success=1)
    return revision, len(routes)


def watch(config, revision, routes):
    """Keep a bounded Watch and periodically refresh its liveness heartbeat."""
    process = subprocess.Popen(
        command(config, "watch", "/cdn/", "--prefix", f"--rev={revision + 1}", "-w", "json"),
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        text=True,
    )
    deadline = time.monotonic() + 600
    try:
        while time.monotonic() < deadline:
            if process.poll() is not None:
                raise RuntimeError("etcd watch ended")
            ready, _, _ = select.select([process.stdout], [], [], 5)
            if not ready:
                heartbeat(config, revision, routes, connected=1, success=1)
                continue
            line = process.stdout.readline()
            if not line:
                raise RuntimeError("etcd watch returned EOF")
            try:
                event = json.loads(line)
                event_revision = int(event.get("header", {}).get("revision", 0))
            except (TypeError, ValueError, json.JSONDecodeError) as exc:
                raise RuntimeError("malformed etcd watch event") from exc
            if event_revision <= revision:
                continue
            revision, routes = reconcile(config)
        return revision, routes
    finally:
        if process.poll() is None:
            process.terminate()
            try:
                process.wait(timeout=2)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait(timeout=2)


def main():
    config = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
    backoff = 1
    revision = routes = 0
    while True:
        try:
            revision, routes = reconcile(config)
            backoff = 1
            revision, routes = watch(config, revision, routes)
        except Exception as exc:
            heartbeat(config, revision, routes, connected=0, success=0)
            print(f"cdn-sync: {type(exc).__name__}: {exc}", file=sys.stderr, flush=True)
            time.sleep(backoff)
            backoff = min(60, backoff * 2)


if __name__ == "__main__":
    main()
