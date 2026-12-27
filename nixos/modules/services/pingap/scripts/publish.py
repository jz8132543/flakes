"""Publish one revision in Pingap's MultiByItem layout without expanding $ENV."""

from base64 import b64decode, b64encode
import hashlib
from http.client import HTTPConnection
import json
from pathlib import Path
import sys
import tomllib

import tomli_w


def encode(value):
    return b64encode(value.encode()).decode()


def request(api, method, payload):
    conn = HTTPConnection(api, timeout=5)
    try:
        conn.request("POST", f"/v3/kv/{method}", json.dumps(payload), {"Content-Type": "application/json"})
        response = conn.getresponse()
        if response.status != 200:
            raise RuntimeError(f"etcd {method}: HTTP {response.status}")
        return json.load(response)
    finally:
        conn.close()


def publish(api, prefix, filename):
    raw = Path(filename).read_bytes()
    digest = hashlib.sha256(raw).hexdigest()
    marker = encode(f"/releases{prefix}")
    current = request(api, "range", {"key": marker}).get("kvs", [])
    previous = json.loads(b64decode(current[0]["value"])) if current else {}
    # Keep online edits across reboots. Only a new declarative release replaces managed entries.
    if previous.get("digest") == digest:
        return

    config = tomllib.loads(raw.decode())
    entries = {"basic.toml": {"basic": config.pop("basic")}}
    for category, items in config.items():
        for name, item in items.items():
            entries[f"{category}/{name}.toml"] = {category: {name: item}}
    changes = [
        {"request_put": {"key": encode(f"{prefix}/{key}"), "value": encode(tomli_w.dumps(item))}}
        for key, item in entries.items()
    ]
    for key in set(previous.get("keys", [])) - entries.keys():
        changes.append({"request_delete_range": {"key": encode(f"{prefix}/{key}")}})
    release = json.dumps({"digest": digest, "keys": sorted(entries)})
    changes.append({"request_put": {"key": marker, "value": encode(release)}})
    revision = current[0]["mod_revision"] if current else 0
    result = request(api, "txn", {
        "compare": [{"key": marker, "target": "MOD", "result": "EQUAL", "mod_revision": revision}],
        "success": changes,
    })
    if not result.get("succeeded"):
        raise RuntimeError("Concurrent Pingap publication; refusing to overwrite it")


if __name__ == "__main__":
    publish(*sys.argv[1:])
