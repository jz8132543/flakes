#!/usr/bin/env python3
"""Publish a validated CDN JSON release to the local etcd HTTP API."""

import argparse
import base64
import hashlib
import http.client
import ipaddress
import json
import os
import re
import tempfile
from pathlib import Path


LABEL = re.compile(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\Z")
MARKER = "/cdn/releases/current"
FORCE = "/cdn/force_origin"
STATES = ("active", "drain", "disabled")


def encode(value):
    return json.dumps(value, sort_keys=True, separators=(",", ":"))


def atomic_write(target, data, mode=0o600, before_replace=None):
    target = Path(target)
    fd, name = tempfile.mkstemp(dir=target.parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as output:
            output.write(data)
            os.fchmod(output.fileno(), mode)
            output.flush()
            os.fsync(output.fileno())
        if before_replace is not None:
            before_replace()
        os.replace(name, target)
        directory = os.open(target.parent, os.O_DIRECTORY)
        try:
            os.fsync(directory)
        finally:
            os.close(directory)
    finally:
        Path(name).unlink(missing_ok=True)


def b64(value):
    return base64.b64encode(value.encode()).decode()


def unb64(value):
    return base64.b64decode(value, validate=True).decode()


def request(api, method, payload):
    conn = http.client.HTTPConnection(api, timeout=5)
    try:
        conn.request("POST", f"/v3/kv/{method}", json.dumps(payload), {"Content-Type": "application/json"})
        response = conn.getresponse()
        body = response.read()
        if response.status != 200:
            raise RuntimeError(f"etcd {method}: HTTP {response.status}")
        return json.loads(body)
    finally:
        conn.close()


def validate_domain(value):
    labels = value.split(".")
    if len(labels) < 2 or len(value) > 253 or labels[-1].isdigit() or any(not LABEL.fullmatch(label) for label in labels):
        raise ValueError("invalid SNI")
    return ".".join(labels)


def validate_release(raw):
    if not isinstance(raw, dict) or set(raw) != {"nodes", "sni", "upstreams"}:
        raise ValueError("release schema")
    if not isinstance(raw["nodes"], list) or not isinstance(raw["sni"], dict) or not isinstance(raw["upstreams"], dict):
        raise ValueError("release types")
    nodes = set()
    for node in raw["nodes"]:
        if not isinstance(node, str) or not LABEL.fullmatch(node) or node in nodes:
            raise ValueError("invalid node")
        nodes.add(node)
    upstreams = {}
    for name, item in raw["upstreams"].items():
        if not LABEL.fullmatch(name) or not isinstance(item, dict) or set(item) - {"ipv4", "ipv6", "port", "check_seconds"}:
            raise ValueError("invalid upstream")
        address4 = item.get("ipv4")
        address6 = item.get("ipv6")
        port = item.get("port")
        if not isinstance(address4, str) or ipaddress.ip_address(address4).version != 4:
            raise ValueError("invalid upstream IPv4")
        if address6 is not None and (not isinstance(address6, str) or ipaddress.ip_address(address6).version != 6):
            raise ValueError("invalid upstream IPv6")
        if type(port) is not int or not 1 <= port <= 65535:
            raise ValueError("invalid upstream port")
        interval = item.get("check_seconds", 15)
        if type(interval) is not int or not 1 <= interval <= 3600:
            raise ValueError("invalid health interval")
        upstreams[name] = {"ipv4": address4, "ipv6": address6, "port": port, "check_seconds": interval}
    sni = {}
    for domain, item in raw["sni"].items():
        domain = validate_domain(domain)
        if domain in sni or not isinstance(item, dict) or set(item) - {"upstream", "enabled", "maintenance"}:
            raise ValueError("invalid SNI record")
        upstream = item.get("upstream")
        if not isinstance(upstream, str) or upstream not in upstreams:
            raise ValueError("unknown SNI upstream")
        if type(item.get("enabled", True)) is not bool or type(item.get("maintenance", False)) is not bool:
            raise ValueError("invalid SNI state")
        sni[domain] = {"upstream": upstream, "enabled": item.get("enabled", True), "maintenance": item.get("maintenance", False)}
    return {"nodes": sorted(nodes), "sni": sni, "upstreams": upstreams}


def snapshot(payload):
    revision = int(payload["header"]["revision"])
    if revision < 1 or payload.get("more"):
        raise ValueError("incomplete etcd range")
    values, versions = {}, {}
    for item in payload.get("kvs", []):
        key = unb64(item["key"])
        values[key] = unb64(item.get("value", ""))
        versions[key] = int(item["mod_revision"])
    return values, versions, revision


def read(api):
    return snapshot(request(api, "range", {"key": b64("/cdn/"), "range_end": b64("/cdn0")}))


def manifest(release):
    records = {f"/cdn/{kind}/{key}": encode(item) for kind in ("sni", "upstreams")
               for key, item in release[kind].items()}
    keys = sorted([*records, *(f"/cdn/nodes/{node}/state" for node in release["nodes"])])
    digest = hashlib.sha256(encode(release).encode()).hexdigest()
    return records, {"digest": digest, "schema": 1, "keys": keys}


def verified(values, config):
    marker = json.loads(values[MARKER])
    raw = {"nodes": config["nodes"], "upstreams": {}, "sni": {}}
    for key in marker["keys"]:
        for kind in ("sni", "upstreams"):
            prefix = f"/cdn/{kind}/"
            if key.startswith(prefix):
                raw[kind][key[len(prefix):]] = json.loads(values[key])
    release = validate_release(raw)
    records, expected = manifest(release)
    if (release["upstreams"] != config["upstreams"] or encode(marker) != encode(expected)
            or any(values[k] != v for k, v in records.items())):
        raise ValueError("inconsistent CDN release")
    nodes = {name: values[f"/cdn/nodes/{name}/state"] for name in config["nodes"]}
    if any(value not in STATES for value in nodes.values()) or values[FORCE] not in ("true", "false"):
        raise ValueError("invalid CDN operation state")
    routes = {name: "cdn_" + route["upstream"] for name, route in release["sni"].items()
              if route["enabled"] and not route["maintenance"]}
    return nodes, routes


def transact(api, versions, updates, obsolete=()):
    # Never rewrite operational keys during an ordinary config release. CAS
    # every touched record, including deletions and first-time initialization.
    compare = [{"key": b64(k), "target": "MOD", "result": "EQUAL", "mod_revision": versions.get(k, 0)}
               for k in sorted({MARKER, *updates, *obsolete})]
    changes = [{"request_put": {"key": b64(k), "value": b64(v)}} for k, v in updates.items()]
    changes.extend({"request_delete_range": {"key": b64(k)}} for k in obsolete)
    if not request(api, "txn", {"compare": compare, "success": changes}).get("succeeded"):
        raise RuntimeError("concurrent CDN update")


def publish(api, filename, dry_run=False, force=False):
    release = validate_release(json.loads(Path(filename).read_text(encoding="utf-8")))
    values, versions, _ = read(api)
    managed, marker = manifest(release)
    managed[MARKER] = encode(marker)
    try:
        previous = json.loads(values.get(MARKER, "{}"))
        owned = {key for key in previous.get("keys", []) if key.startswith(("/cdn/sni/", "/cdn/upstreams/"))}
    except (ValueError, TypeError, AttributeError):
        if not force:
            raise ValueError("invalid previous marker; explicit reload required") from None
        owned = set()
    for node in release["nodes"]:
        key = f"/cdn/nodes/{node}/state"
        if key not in values:
            managed[key] = "active"
        elif values[key] not in STATES:
            raise ValueError(f"invalid existing node state: {node}")
    if values.get(FORCE) not in ("true", "false"):
        if FORCE in values:
            raise ValueError("invalid existing force-origin state")
        managed[FORCE] = "false"
    if dry_run:
        return json.dumps({"digest": marker["digest"], "keys": len(marker["keys"]) + 2, "force": force}, sort_keys=True)
    if not force and all(values.get(k) == v for k, v in managed.items()):
        return "unchanged"
    transact(api, versions, managed, owned - managed.keys())
    return marker["digest"]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--api", required=True)
    parser.add_argument("--input", required=True)
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--force", action="store_true")
    args = parser.parse_args()
    print(publish(args.api, args.input, args.dry_run, args.force))


if __name__ == "__main__":
    main()
