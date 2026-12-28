#!/usr/bin/env python3
"""Local CDN control-plane state and operator commands.

The state file contains no credentials. It is deliberately small and is
replaced as one file so the DNS process never consumes a partially-written
snapshot.
"""

import argparse
import fcntl
import json
import math
import os
from pathlib import Path
import subprocess
import tempfile
import time
import urllib.request


def atomic_write(path, payload):
    target = Path(path)
    target.parent.mkdir(parents=True, exist_ok=True)
    fd, name = tempfile.mkstemp(prefix=f".{target.name}.", dir=target.parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as output:
            json.dump(payload, output, sort_keys=True, separators=(",", ":"))
            output.write("\n")
            os.fchmod(output.fileno(), 0o644)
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


def template(path):
    with open(path, encoding="utf-8") as source:
        value = json.load(source)
    nodes = value.get("nodes")
    routes = value.get("routes")
    if not isinstance(nodes, list) or not isinstance(routes, list):
        raise ValueError("invalid CDN state template")
    if any(not isinstance(node, str) for node in nodes) or any(not isinstance(route, str) for route in routes):
        raise ValueError("invalid CDN state template values")
    return sorted(set(nodes)), sorted(set(routes))


def locked(path):
    Path(path).parent.mkdir(parents=True, exist_ok=True)
    lock = open(path + ".lock", "a", encoding="ascii")
    fcntl.flock(lock, fcntl.LOCK_EX)
    return lock


def normalize(value, nodes, routes):
    if not isinstance(value, dict) or set(value) - {"nodes", "force_origin", "load", "routes", "updated_at"}:
        raise ValueError("invalid state")
    states = value.get("nodes")
    if not isinstance(states, dict) or set(states) != set(nodes):
        raise ValueError("invalid node state")
    if any(state not in ("active", "drain", "disabled") for state in states.values()):
        raise ValueError("invalid node state")
    if type(value.get("force_origin")) is not bool:
        raise ValueError("invalid force-origin state")
    updated_at = value.get("updated_at", 0)
    if type(updated_at) not in (int, float) or not math.isfinite(updated_at) or updated_at < 0:
        raise ValueError("invalid state timestamp")
    selected = value.get("routes")
    if not isinstance(selected, list) or any(not isinstance(route, str) for route in selected):
        raise ValueError("invalid route state")
    load = value.get("load", {})
    if not isinstance(load, dict):
        raise ValueError("invalid load state")
    for node, sample in load.items():
        if node not in nodes or not isinstance(sample, dict) or set(sample) != {"connections", "errors"}:
            raise ValueError("invalid load state")
        if any(type(sample[key]) not in (int, float) or not 0 <= sample[key] <= 1 for key in sample):
            raise ValueError("invalid load state")
    return {
        "nodes": {node: states[node] for node in nodes},
        "force_origin": value["force_origin"],
        "load": load,
        "routes": sorted(set(selected) & set(routes)),
        "updated_at": value.get("updated_at", 0),
    }


def initial(path, template_path):
    nodes, routes = template(template_path)
    lock = locked(path)
    try:
        target = Path(path)
        if not target.exists():
            value = {"nodes": {node: "active" for node in nodes}, "force_origin": False, "load": {}, "routes": routes}
        else:
            try:
                existing = read_state(path)
                old_nodes = existing.get("nodes") if isinstance(existing, dict) else None
                if not isinstance(old_nodes, dict):
                    raise ValueError("invalid node state")
                candidate = {
                    **existing,
                    "nodes": {node: old_nodes.get(node, "active") for node in nodes},
                    "load": {
                        node: sample
                        for node, sample in (existing.get("load", {}) if isinstance(existing.get("load", {}), dict) else {}).items()
                        if node in nodes
                    },
                    "routes": routes,
                }
                value = normalize(candidate, nodes, routes)
            except (OSError, TypeError, ValueError, json.JSONDecodeError) as exc:
                print(f"cdn-state: retaining invalid state for DNS fail-safe: {exc}", flush=True)
                return
        value["updated_at"] = time.time()
        atomic_write(path, value)
    finally:
        lock.close()


def read_state(path):
    with open(path, encoding="utf-8") as source:
        return json.load(source)


def write_state(path, state, nodes, routes):
    lock = locked(path)
    try:
        value = normalize(state, nodes, routes)
        value["updated_at"] = time.time()
        atomic_write(path, value)
    finally:
        lock.close()


def etcd_state(args, node, state):
    if not args.etcdctl:
        return
    subprocess.run(
        [args.etcdctl, f"--endpoints={args.etcd_endpoint}", "put", f"/cdn/nodes/{node}/state", state],
        check=True,
        timeout=10,
        stdout=subprocess.DEVNULL,
    )


def status(args):
    value = read_state(args.state)
    try:
        with urllib.request.urlopen(f"http://127.0.0.1:{args.status_port}/status", timeout=2) as response:
            dns = json.loads(response.read())
    except Exception as exc:
        dns = {"unavailable": str(exc)}
    print(json.dumps({"control": value, "dns": dns}, indent=2, sort_keys=True))


def command(args):
    nodes, routes = template(args.template)
    if args.action == "status":
        status(args)
        return
    if args.action == "reload-etcd":
        subprocess.run([args.systemctl, "restart", "cdn-seed.service"], check=True, timeout=40)
        print("cdn-seed restarted")
        return
    lock = locked(args.state)
    try:
        value = normalize(read_state(args.state), nodes, routes)
        if args.action in ("drain", "undrain"):
            if args.node not in nodes:
                raise SystemExit(f"unknown CDN node: {args.node}")
            state = "drain" if args.action == "drain" else "active"
            etcd_state(args, args.node, state)
            value["nodes"][args.node] = state
        elif args.action == "force-origin":
            value["force_origin"] = True
        elif args.action == "resume-edges":
            value["force_origin"] = False
        value["updated_at"] = time.time()
        atomic_write(args.state, value)
    finally:
        lock.close()
    print(json.dumps(value, sort_keys=True))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("action", choices=("ensure", "status", "drain", "undrain", "force-origin", "resume-edges", "reload-etcd"))
    parser.add_argument("node", nargs="?")
    parser.add_argument("--state", required=True)
    parser.add_argument("--template", required=True)
    parser.add_argument("--interval", type=int, default=15)
    parser.add_argument("--status-port", type=int, default=9131)
    parser.add_argument("--etcdctl")
    parser.add_argument("--etcd-endpoint", default="http://127.0.0.1:2379")
    parser.add_argument("--systemctl", default="systemctl")
    args = parser.parse_args()
    if args.action == "ensure":
        while True:
            initial(args.state, args.template)
            time.sleep(args.interval)
    else:
        command(args)


if __name__ == "__main__":
    main()
