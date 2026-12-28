#!/usr/bin/env python3
"""Regression tests for release verification and offline route persistence."""

import importlib.util
from pathlib import Path
import tempfile
import unittest


ROOT = Path(__file__).parents[1] / "nixos/modules/services/cdn/scripts"


def load(name, filename):
    spec = importlib.util.spec_from_file_location(name, ROOT / filename)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


publish = load("cdn_publish", "publish.py")
sync = load("cdn_sync", "sync.py")


class SyncTests(unittest.TestCase):
    def setUp(self):
        self.release = {
            "nodes": ["hkg0", "lax0"],
            "upstreams": {"fra0": {"ipv4": "192.0.2.1", "ipv6": None, "port": 443, "check_seconds": 15}},
            "sni": {
                "m.example.test": {"upstream": "fra0", "enabled": True, "maintenance": False},
                "old.example.test": {"upstream": "fra0", "enabled": False, "maintenance": False},
            },
        }
        records, marker = publish.manifest(self.release)
        self.values = dict(records)
        self.values[publish.MARKER] = publish.encode(marker)
        self.values[publish.FORCE] = "false"
        self.values.update({f"/cdn/nodes/{node}/state": "active" for node in self.release["nodes"]})
        self.config = {"nodes": self.release["nodes"], "upstreams": self.release["upstreams"]}

    def test_verifies_manifest_and_only_active_sni(self):
        self.assertEqual(sync.route_map(self.values, self.config), {"m.example.test": "cdn_fra0"})
        self.values["/cdn/sni/m.example.test"] = '{"enabled":true}'
        with self.assertRaisesRegex(ValueError, "release digest mismatch"):
            sync.route_map(self.values, self.config)

    def test_rejects_unpinned_upstream_and_bad_node_state(self):
        self.values["/cdn/nodes/hkg0/state"] = "broken"
        with self.assertRaisesRegex(ValueError, "invalid node state"):
            sync.route_map(self.values, self.config)
        self.values["/cdn/nodes/hkg0/state"] = "active"
        self.config["upstreams"] = {"fra0": {"ipv4": "203.0.113.5", "ipv6": None, "port": 443, "check_seconds": 15}}
        with self.assertRaisesRegex(ValueError, "differs from Nix"):
            sync.route_map(self.values, self.config)

    def test_snapshot_atomically_persists_runtime_map(self):
        routes = sync.route_map(self.values, self.config)
        with tempfile.TemporaryDirectory() as temporary:
            config = {**self.config, "map": str(Path(temporary) / "routes.map"), "snapshot": str(Path(temporary) / "snapshot.json")}
            sync.snapshot(config, self.values, 42, routes)
            self.assertEqual(Path(config["map"]).read_text(), "m.example.test cdn_fra0\n")
            self.assertEqual(Path(config["snapshot"]).read_text().find('"revision":42') >= 0, True)


if __name__ == "__main__":
    unittest.main()
