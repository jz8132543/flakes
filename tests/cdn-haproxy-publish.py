#!/usr/bin/env python3
"""Regression tests for the CDN JSON release CAS publisher."""

import base64
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest


SOURCE = Path(__file__).parents[1] / "nixos/modules/services/cdn/scripts/publish.py"
spec = importlib.util.spec_from_file_location("cdn_publish", SOURCE)
publish = importlib.util.module_from_spec(spec)
spec.loader.exec_module(publish)


def b64(value):
    return base64.b64encode(value.encode()).decode()


class FakeEtcd:
    def __init__(self):
        self.values = {}
        self.revision = 1
        self.calls = []
        self.race = False

    def request(self, _api, method, payload):
        self.calls.append((method, payload))
        if method == "range":
            prefix = base64.b64decode(payload["key"]).decode()
            end = base64.b64decode(payload["range_end"]).decode()
            kvs = [
                {"key": b64(key), "value": b64(value), "mod_revision": self.revision}
                for key, value in self.values.items()
                if prefix <= key < end
            ]
            return {"header": {"revision": self.revision}, "kvs": kvs}
        if method == "txn":
            if self.race:
                self.race = False
                return {"succeeded": False}
            for compare in payload["compare"]:
                key = base64.b64decode(compare["key"]).decode()
                current = self.revision if key in self.values else 0
                if current != compare["mod_revision"]:
                    return {"succeeded": False}
            if not payload["success"]:
                return {"succeeded": False}
            self.revision += 1
            for change in payload["success"]:
                if "request_put" in change:
                    value = change["request_put"]
                    self.values[base64.b64decode(value["key"]).decode()] = base64.b64decode(value["value"]).decode()
                else:
                    key = base64.b64decode(change["request_delete_range"]["key"]).decode()
                    self.values.pop(key, None)
            return {"succeeded": True}
        raise AssertionError(method)


class PublishTests(unittest.TestCase):
    def setUp(self):
        self.etcd = FakeEtcd()
        self.original = publish.request
        publish.request = self.etcd.request
        self.file = tempfile.NamedTemporaryFile(mode="w", suffix=".json", delete=False)
        json.dump(
            {
                "nodes": ["hkg0"],
                "upstreams": {"fra0": {"ipv4": "192.0.2.1", "ipv6": None, "port": 443, "check_seconds": 15}},
                "sni": {"m.example.test": {"upstream": "fra0", "enabled": True, "maintenance": False}},
            },
            self.file,
        )
        self.file.close()

    def tearDown(self):
        publish.request = self.original
        Path(self.file.name).unlink()

    def test_cas_idempotence_and_missing_key_repair(self):
        first = publish.publish("127.0.0.1:2379", self.file.name)
        self.assertEqual(len(self.etcd.calls), 2)
        self.assertEqual(publish.publish("127.0.0.1:2379", self.file.name), "unchanged")
        self.etcd.values.pop("/cdn/sni/m.example.test")
        repaired = publish.publish("127.0.0.1:2379", self.file.name)
        self.assertEqual(repaired, first)
        self.assertIn("/cdn/sni/m.example.test", self.etcd.values)
        self.etcd.values["/cdn/nodes/hkg0/state"] = "drain"
        publish.publish("127.0.0.1:2379", self.file.name, force=True)
        self.assertEqual(self.etcd.values["/cdn/nodes/hkg0/state"], "drain")

    def test_dry_run_and_force_do_not_leak_or_skip_cas(self):
        publish.publish("127.0.0.1:2379", self.file.name)
        calls = len(self.etcd.calls)
        result = publish.publish("127.0.0.1:2379", self.file.name, dry_run=True)
        self.assertIn('"keys": 5', result)
        self.assertEqual(len(self.etcd.calls), calls + 1)
        self.assertEqual(publish.publish("127.0.0.1:2379", self.file.name, force=True) != "unchanged", True)

    def test_every_modified_key_is_cas_protected(self):
        self.etcd.race = True
        with self.assertRaisesRegex(RuntimeError, "concurrent"):
            publish.publish("127.0.0.1:2379", self.file.name)

    def test_malformed_operational_state_is_not_silently_reset(self):
        publish.publish("127.0.0.1:2379", self.file.name)
        self.etcd.values["/cdn/nodes/hkg0/state"] = "oops"
        with self.assertRaisesRegex(ValueError, "invalid existing node state"):
            publish.publish("127.0.0.1:2379", self.file.name)


if __name__ == "__main__":
    unittest.main()
