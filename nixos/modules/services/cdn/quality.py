"""Optional Komari-backed Beijing carrier quality input for CDN steering."""

import math
import re
import time
from urllib.parse import urlencode


_NODE_ID = re.compile(r"^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$")
_TARGETS = {
    "beijing-ct": ("ct", "telecom"),
    "beijing-cu": ("cu", "unicom"),
    "beijing-cm": ("cm", "mobile"),
}
_FAMILIES = (("4", "ipv4"), ("6", "ipv6"))
_MAX_NODES = 64


def _number(value, minimum, maximum):
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return None
    try:
        value = float(value)
    except (OverflowError, ValueError):
        return None
    if not math.isfinite(value) or value < minimum or value > maximum:
        return None
    return value


def _nodes(value):
    if not isinstance(value, list) or len(value) > _MAX_NODES:
        return None

    result = []
    edges = set()
    identifiers = set()
    for node in value:
        if not isinstance(node, dict):
            return None
        edge = node.get("edge")
        identifier = node.get("id")
        name = node.get("name")
        if (
            not isinstance(edge, str)
            or not edge
            or len(edge) > 48
            or any(ord(char) < 32 or ord(char) == 127 for char in edge)
            or not isinstance(name, str)
            or not name
            or len(name) > 48
            or any(ord(char) < 32 or ord(char) == 127 for char in name)
            or not isinstance(identifier, str)
            or not _NODE_ID.fullmatch(identifier)
            or edge in edges
            or identifier in identifiers
        ):
            return None
        edges.add(edge)
        identifiers.add(identifier)
        result.append((edge, identifier, name))
    return result


def _quality(target, carrier, now_ms, max_age_ms):
    if (
        not isinstance(target, dict)
        or target.get("enabled") is not True
        or target.get("city") != "Beijing"
        or target.get("province") != "Beijing"
        or target.get("carrier") != carrier
    ):
        return None

    directions = target.get("directions")
    if not isinstance(directions, dict):
        return None
    measurement = directions.get("node_to_mainland")
    if (
        not isinstance(measurement, dict)
        or measurement.get("state") != "measured"
        or measurement.get("status") != "measured"
    ):
        return None

    measured_at = measurement.get("measured_at")
    if isinstance(measured_at, bool) or not isinstance(measured_at, int):
        return None
    age_ms = now_ms - measured_at
    if age_ms < -5000 or age_ms > max_age_ms:
        return None

    stats = measurement.get("stats")
    if not isinstance(stats, dict):
        return None
    sent = stats.get("sent")
    received = stats.get("received")
    if (
        isinstance(sent, bool)
        or not isinstance(sent, int)
        or sent < 1
        or sent > 100
        or isinstance(received, bool)
        or not isinstance(received, int)
        or received < 0
        or received > sent
    ):
        return None

    failure_percent = _number(stats.get("connection_failure_percent"), 0, 100)
    if failure_percent is None:
        return None

    mean_ms = stats.get("mean_ms")
    if received == 0:
        if mean_ms is not None:
            return None
        latency_quality = 1.0
    else:
        mean_ms = _number(mean_ms, 0, 3000)
        if mean_ms is None:
            return None
        latency_quality = 1.0 / (1.0 + mean_ms / 250.0)

    jitter_ms = stats.get("jitter_ms")
    if jitter_ms is None:
        jitter_quality = 1.0
    else:
        jitter_ms = _number(jitter_ms, 0, 3000)
        if jitter_ms is None:
            return None
        jitter_quality = 1.0 / (1.0 + jitter_ms / 100.0)

    # Komari's TCP samples expose connection failures, not ICMP packet loss.
    reliability_quality = max(0.05, 1.0 - failure_percent / 100.0)
    score = latency_quality * reliability_quality * jitter_quality
    return score if 0.0 < score <= 1.0 else None


def sample(config, fetch_json):
    """Return fresh edge/family/carrier modifiers, or {} for neutral fallback."""
    if not isinstance(config, dict) or not callable(fetch_json):
        return {}
    komari = config.get("komari")
    if not isinstance(komari, dict):
        return {}

    host = komari.get("host")
    port = komari.get("port")
    path = komari.get("path")
    nodes = _nodes(komari.get("nodes"))
    timeout = _number(komari.get("timeout"), 0.01, 3.0)
    socket_timeout = _number(komari.get("socket_timeout"), 0.01, 1.0)
    max_age = _number(komari.get("max_age"), 1, 3600)
    if (
        host not in ("127.0.0.1", "::1")
        or isinstance(port, bool)
        or not isinstance(port, int)
        or not 1 <= port <= 65535
        or path != "/komari-network-quality/v1/public/summary"
        or nodes is None
        or not nodes
        or timeout is None
        or socket_timeout is None
        or max_age is None
    ):
        return {}

    deadline = time.monotonic() + timeout
    now_ms = int(time.time() * 1000)
    result = {}
    for edge, identifier, name in nodes:
        for family, family_name in _FAMILIES:
            if time.monotonic() >= deadline:
                return result
            query = urlencode({"node": identifier, "range": "1h", "ip_version": family})
            try:
                response = fetch_json(
                    host,
                    port,
                    f"{path}?{query}",
                    deadline,
                    socket_timeout,
                )
            except Exception:
                continue
            if (
                not isinstance(response, dict)
                or response.get("version") != 1
                or response.get("node") != identifier
            ):
                continue
            registered_nodes = response.get("nodes")
            if not isinstance(registered_nodes, list) or not any(
                isinstance(registered, dict)
                and registered.get("id") == identifier
                and registered.get("name") == name
                for registered in registered_nodes
            ):
                continue

            targets = response.get("targets")
            if not isinstance(targets, list) or len(targets) > 128:
                continue
            for target in targets:
                if not isinstance(target, dict):
                    continue
                target_id = target.get("id")
                if not isinstance(target_id, str):
                    continue
                target_info = _TARGETS.get(target_id)
                if target_info is None:
                    continue
                carrier_key, carrier = target_info
                score = _quality(target, carrier, now_ms, int(max_age * 1000))
                if score is not None:
                    result[(edge, family_name, carrier_key)] = score
    return result
