#!/usr/bin/env python3
"""Regression tests for the atomic local CDN operator state."""

import importlib.util
import json
from pathlib import Path
import tempfile
import unittest


SOURCE = Path(__file__).parents[1] / "nixos/modules/services/cdn/scripts/control.py"
spec = importlib.util.spec_from_file_location("cdn_control", SOURCE)
control = importlib.util.module_from_spec(spec)
spec.loader.exec_module(control)


class ControlTests(unittest.TestCase):
    def test_ensure_preserves_drain_and_tracks_new_routes_atomically(self):
        with tempfile.TemporaryDirectory() as temporary:
            state = Path(temporary) / "state.json"
            template = Path(temporary) / "template.json"
            template.write_text(json.dumps({"nodes": ["hkg0"], "routes": ["m.example.test"]}))
            control.initial(str(state), str(template))
            value = control.read_state(str(state))
            value["nodes"]["hkg0"] = "drain"
            value["force_origin"] = True
            control.write_state(str(state), value, ["hkg0"], ["m.example.test"])
            template.write_text(json.dumps({"nodes": ["hkg0", "sjc0"], "routes": ["m.example.test", "zone.example.test"]}))
            control.initial(str(state), str(template))
            result = control.read_state(str(state))
            self.assertEqual(result["nodes"], {"hkg0": "drain", "sjc0": "active"})
            self.assertTrue(result["force_origin"])
            self.assertEqual(result["routes"], ["m.example.test", "zone.example.test"])
            self.assertGreater(result["updated_at"], 0)

    def test_invalid_state_is_not_overwritten_with_active_edges(self):
        with tempfile.TemporaryDirectory() as temporary:
            state = Path(temporary) / "state.json"
            template = Path(temporary) / "template.json"
            template.write_text(json.dumps({"nodes": ["hkg0"], "routes": ["m.example.test"]}))
            state.write_text('{"broken":true}')
            control.initial(str(state), str(template))
            self.assertEqual(json.loads(state.read_text()), {"broken": True})


if __name__ == "__main__":
    unittest.main()
