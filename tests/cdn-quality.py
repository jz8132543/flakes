#!/usr/bin/env python3
import copy
import unittest
from urllib.parse import parse_qs, urlsplit

import quality


NOW_MS = 1_800_000_000_000
NODE_ID = "11111111-1111-4111-8111-111111111111"
NODE_NAME = "fra0"


def measured(mean_ms=100, failure=0, jitter_ms=10, measured_at=NOW_MS):
    received = 0 if mean_ms is None else 5
    return {
        "state": "measured",
        "status": "measured",
        "measured_at": measured_at,
        "stats": {
            "sent": 5,
            "received": received,
            "connection_failure_percent": failure,
            "mean_ms": mean_ms,
            "jitter_ms": jitter_ms,
        },
    }


def target(target_id, carrier, direction=None, enabled=True):
    return {
        "id": target_id,
        "province": "Beijing",
        "city": "Beijing",
        "carrier": carrier,
        "enabled": enabled,
        "directions": {
            "node_to_mainland": direction or measured(),
            "mainland_to_node": measured(mean_ms=1),
        },
    }


def summary(targets, node_name=NODE_NAME, node_id=NODE_ID):
    return {
        "version": 1,
        "node": node_id,
        "nodes": [{"id": node_id, "name": node_name}],
        "targets": targets,
    }


def config(nodes=None):
    return {
        "komari": {
            "host": "127.0.0.1",
            "port": 25774,
            "path": "/komari-network-quality/v1/public/summary",
            "nodes": (
                [{"edge": NODE_NAME, "id": NODE_ID, "name": NODE_NAME}]
                if nodes is None
                else nodes
            ),
            "timeout": 1.0,
            "socket_timeout": 0.25,
            "max_age": 600,
        }
    }


class FixtureFetcher:
    def __init__(self, responses):
        self.responses = responses
        self.calls = []

    def __call__(self, host, port, path, deadline, socket_timeout):
        self.calls.append((host, port, path, deadline, socket_timeout))
        query = parse_qs(urlsplit(path).query)
        return copy.deepcopy(self.responses.get((query["node"][0], query["ip_version"][0])))


class CdnQualityTests(unittest.TestCase):
    def setUp(self):
        self.now = quality.time.time
        quality.time.time = lambda: NOW_MS / 1000

    def tearDown(self):
        quality.time.time = self.now

    def test_scores_enabled_beijing_targets_using_the_mapped_node(self):
        response = summary(
            [
                target("beijing-ct", "telecom", measured(100, 20, 20)),
                target("beijing-cu", "unicom", measured(50, 0, None)),
                target("beijing-cm", "mobile", measured(300, 50, 0)),
            ]
        )
        fetch = FixtureFetcher({(NODE_ID, "4"): response, (NODE_ID, "6"): response})

        result = quality.sample(config(), fetch)

        self.assertAlmostEqual(result[("fra0", "ipv4", "ct")], (1 / 1.4) * 0.8 * (1 / 1.2))
        self.assertAlmostEqual(result[("fra0", "ipv6", "cu")], 1 / 1.2)
        self.assertGreater(result[("fra0", "ipv4", "cm")], 0)
        self.assertLessEqual(max(result.values()), 1)
        self.assertEqual(len(result), 6)
        self.assertEqual(len(fetch.calls), 2)
        self.assertEqual(len({call[3] for call in fetch.calls}), 1)
        for host, port, path, deadline, socket_timeout in fetch.calls:
            self.assertEqual((host, port), ("127.0.0.1", 25774))
            query = parse_qs(urlsplit(path).query)
            self.assertEqual(query["node"], [NODE_ID])
            self.assertEqual(query["range"], ["1h"])
            self.assertIn(query["ip_version"][0], ("4", "6"))
            self.assertGreater(deadline, quality.time.monotonic())
            self.assertEqual(socket_timeout, 0.25)

    def test_ignores_stale_wrong_direction_disabled_and_invalid_rows(self):
        stale = measured(measured_at=NOW_MS - 600_001)
        invalid = measured()
        invalid["stats"]["mean_ms"] = float("nan")
        response = summary(
            [
                target(
                    "beijing-ct",
                    "telecom",
                    {
                        "state": "stale",
                        "status": "measured",
                        "measured_at": stale["measured_at"],
                        "stats": stale["stats"],
                    },
                ),
                target("beijing-cu", "unicom", invalid),
                target("beijing-cm", "mobile", enabled=False),
            ]
        )
        response["targets"][0]["directions"]["mainland_to_node"] = measured()
        fetch = FixtureFetcher({(NODE_ID, family): response for family in ("4", "6")})

        self.assertEqual(quality.sample(config(), fetch), {})

    def test_rejects_a_node_name_or_uuid_mismatch(self):
        response = summary([target("beijing-ct", "telecom")], node_name="other")
        fetch = FixtureFetcher({(NODE_ID, family): response for family in ("4", "6")})

        self.assertEqual(quality.sample(config(), fetch), {})

    def test_ignores_unbounded_numbers_and_malformed_target_ids(self):
        huge = measured()
        huge["stats"]["mean_ms"] = 10**1000
        malformed_id = target("beijing-cu", "unicom")
        malformed_id["id"] = []
        response = summary(
            [
                target("beijing-ct", "telecom", huge),
                malformed_id,
                target("beijing-cm", "mobile", enabled=False),
            ]
        )
        fetch = FixtureFetcher({(NODE_ID, family): response for family in ("4", "6")})

        self.assertEqual(quality.sample(config(), fetch), {})

    def test_all_failed_connection_batch_has_a_positive_bounded_modifier(self):
        response = summary(
            [target("beijing-ct", "telecom", measured(None, 100, None))]
        )
        fetch = FixtureFetcher({(NODE_ID, family): response for family in ("4", "6")})

        result = quality.sample(config(), fetch)

        self.assertEqual(result[("fra0", "ipv4", "ct")], 0.05)
        self.assertEqual(result[("fra0", "ipv6", "ct")], 0.05)

    def test_empty_or_invalid_node_mapping_is_neutral_without_fetching(self):
        fetch = FixtureFetcher({})

        self.assertEqual(quality.sample(config(nodes=[]), fetch), {})
        self.assertEqual(
            quality.sample(
                config(nodes=[{"edge": "fra0", "id": "not-a-uuid", "name": "fra0"}]),
                fetch,
            ),
            {},
        )
        self.assertEqual(fetch.calls, [])


if __name__ == "__main__":
    unittest.main()
