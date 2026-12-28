#!/usr/bin/env python3
"""Local authoritative DNS with fail-closed, background-only CDN sampling.

Weights expand repeated address records; recursive resolvers may deduplicate them.
No persisted health is trusted on startup. Public DNS is served by CoreDNS;
this process binds DNS and its operational HTTP interface only to loopback.
"""

from concurrent.futures import ThreadPoolExecutor, wait
from dataclasses import dataclass, field
from datetime import datetime
from http.server import BaseHTTPRequestHandler
import http.client
import ipaddress
import json
import logging
import math
import random
import re
import signal
import socket
import socketserver
import ssl
import struct
import sys
import threading
import time

from dnslib import A, AAAA, CNAME, DNSHeader, DNSRecord, EDNSOption, NS, QTYPE, RCODE, RR, SOA


LOG = logging.getLogger("atc-steering")
LABEL = re.compile(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\Z")
RFC3339 = re.compile(r"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})\Z")
FAMILIES = ("ipv4", "ipv6")
MAX_BODY = 1024 * 1024
MAX_STATE = 128 * 1024
ECS_OPTION = 8
QUALITY_REGIONS = ("ct", "cu", "cm")


def json_object(pairs):
    result = dict(pairs)
    if len(result) != len(pairs):
        raise ValueError("duplicate_json_key")
    return result


def reject_constant(value):
    raise ValueError("nonfinite_json")


def number(value, low=0, high=None):
    if type(value) not in (int, float) or not math.isfinite(value):
        raise ValueError("not_number")
    if value < low or (high is not None and value > high):
        raise ValueError("out_of_range")
    return float(value)


def timestamp(value):
    if not isinstance(value, str) or not RFC3339.fullmatch(value):
        raise ValueError("timestamp")
    return datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp()


def fresh(stamp, now, age):
    return -2 <= now - stamp <= age


def monitor_health(payload, name, now, max_age):
    try:
        cache = payload["caches"][name]
        if any(type(cache[key]) is not bool for key in ("isAvailable", "ipv4Available", "ipv6Available")):
            return {}, "monitor_malformed", 0
        stamp = timestamp(cache["lastPoll"])
        if not fresh(stamp, now, max_age):
            return {}, "monitor_stale", 0
        if not cache["isAvailable"]:
            return {}, "monitor_down", stamp
        return {family: cache[family + "Available"] for family in FAMILIES}, "ok", stamp
    except (KeyError, TypeError, ValueError, OverflowError, OSError):
        return {}, "monitor_malformed" if payload is not None else "monitor_read_error", 0


def performance(payload, now, max_age):
    """Hard readiness gates are separate from bounded pressure penalties."""
    if payload is None:
        return 0, "metrics_read_error", 0
    try:
        cdn = payload["cdn"]
        if type(cdn["schema"]) is not int or cdn["schema"] != 1 or type(cdn["ready"]) is not bool:
            raise ValueError("schema")
        stamp = number(cdn["sampled_at"])
        if not fresh(stamp, now, max_age):
            return 0, "metrics_stale", stamp
        if not cdn["ready"]:
            return 0, "worker_not_ready", stamp
        available = number(cdn["memory_available_ratio"], high=1)
        steal = number(cdn["cpu_steal_ratio"], high=1)
        cpu = number(cdn["cpu_pressure"], high=1)
        memory = number(cdn["memory_pressure"], high=1)
        tcp = number(cdn["tcp_memory_ratio"])
        close_wait = number(cdn["close_wait"])
        queue = number(cdn["listener_queue"])
        capacity = number(cdn["listener_capacity"], low=1)
        if any(type(cdn[key]) is not int for key in ("close_wait", "listener_queue", "listener_capacity")):
            raise ValueError("counts")
        if available == 0:
            return 0, "memory_exhausted", stamp
        if queue >= capacity:
            return 0, "listener_saturated", stamp
        # Pressure (including CPU=100%) never alone makes a ready pool empty.
        pressure = max(
            1 - min(1, available / 0.15), memory, steal, cpu * 0.6,
            min(1, max(0, (tcp - 0.5) / 0.5)),
            min(1, close_wait / capacity), min(1, queue / capacity),
        )
        return max(0.1, 1 - 0.9 * pressure), "ok" if pressure < 0.1 else "pressure", stamp
    except (KeyError, TypeError, ValueError, OverflowError):
        return 0, "metrics_malformed", 0


def parse_state(payload, edge_names, route_hosts, now=None, max_age=90):
    """Validate one atomic control-plane snapshot; invalid input closes all edges."""
    if not isinstance(payload, dict) or set(payload) - {"nodes", "force_origin", "load", "routes", "updated_at"}:
        raise ValueError("state_shape")
    if not {"nodes", "force_origin", "routes", "updated_at"} <= set(payload):
        raise ValueError("state_missing_field")
    now = time.time() if now is None else now
    updated_at = number(payload["updated_at"], low=0)
    if updated_at > now + 30 or now - updated_at > max_age:
        raise ValueError("state_stale")
    nodes = payload["nodes"]
    if not isinstance(nodes, dict) or any(
        not isinstance(name, str) or name not in edge_names or state not in ("active", "drain", "disabled")
        for name, state in nodes.items()
    ):
        raise ValueError("state_nodes")
    if type(payload["force_origin"]) is not bool:
        raise ValueError("state_force_origin")
    routes = payload["routes"]
    if not isinstance(routes, list) or any(not isinstance(route, str) or route not in route_hosts for route in routes):
        raise ValueError("state_routes")
    if len(set(routes)) != len(routes):
        raise ValueError("state_duplicate_route")
    load = payload.get("load", {})
    if not isinstance(load, dict) or any(name not in edge_names for name in load):
        raise ValueError("state_load")
    normalized_load = {}
    for name, values in load.items():
        if not isinstance(values, dict) or set(values) != {"connections", "errors"}:
            raise ValueError("state_load_fields")
        normalized_load[name] = {
            key: number(value, high=1) for key, value in values.items()
        }
    return {
        "nodes": dict(nodes),
        "force_origin": payload["force_origin"],
        "load": normalized_load,
        "routes": set(routes),
        "updated_at": updated_at,
    }


def parse_ecs(option):
    """Parse RFC 7871 ECS without inferring address bits absent from the query."""
    data = getattr(option, "data", None)
    if not isinstance(data, bytes) or len(data) < 4:
        raise ValueError("ecs_short")
    family, source, scope = struct.unpack("!HBB", data[:4])
    if family not in (1, 2):
        if scope != 0:
            raise ValueError("ecs_scope")
        return {
            "family": family,
            "unknown": True,
            "response": lambda response_scope: EDNSOption(
                ECS_OPTION, data[:2] + data[2:3] + bytes((response_scope,)) + data[4:]
            ),
            "region": None,
            "scope": 0,
        }
    bits = 32 if family == 1 else 128
    if source > bits or scope != 0:
        raise ValueError("ecs_prefix")
    size = (source + 7) // 8
    address = data[4:]
    if len(address) != size:
        raise ValueError("ecs_length")
    if source % 8 and address and address[-1] & ((1 << (8 - source % 8)) - 1):
        raise ValueError("ecs_host_bits")
    padded = address.ljust(bits // 8, b"\0")
    ip = ipaddress.ip_address(padded)
    network = ipaddress.ip_network(f"{ip}/{source}", strict=False)
    return {
        "family": family,
        "unknown": False,
        "network": network,
        "source": source,
        "address": address,
        "response": lambda response_scope: EDNSOption(
            ECS_OPTION, struct.pack("!HBB", family, source, response_scope) + address
        ),
        "region": None,
        "scope": 0,
    }


def p95(values):
    if not values:
        return 0.0
    ordered = sorted(values)
    return ordered[max(0, math.ceil(0.95 * len(ordered)) - 1)]


@dataclass
class Admission:
    successes: int = 0
    admitted_at: float | None = None
    score: float = 0
    reason: str = "startup"
    last_monitor: float = 0
    last_metrics: float = 0
    logged_at: float = -math.inf


@dataclass
class HaproxyAdmission:
    successes: int = 0
    failures: int = 0
    admitted_at: float | None = None
    ewma_latency: float = 0
    score: float = 0
    last_success: float = 0
    tcp_rtt: float = 0
    ttfb: float = 0
    status: int = 0
    reason: str = "startup"
    logged_at: float = -math.inf
    history: list = field(default_factory=list)


class Scheduler:
    def __init__(self, config, rng=None, wall=time.time, monotonic=time.monotonic):
        self.config = config
        self.wall = wall
        self.monotonic = monotonic
        self.rng = rng or random.SystemRandom()
        self.lock = threading.Lock()
        self.zone = config["zone"].lower().rstrip(".") + "."
        if len(self.zone) > 200 or any(not LABEL.fullmatch(s) for s in self.zone.rstrip(".").split(".")):
            raise ValueError("invalid_zone")
        self.edges = config["edges"]
        self.origins = config["origins"]
        self.services = config["services"]
        self.haproxy = config.get("haproxy", False)
        if type(self.haproxy) is not bool:
            raise ValueError("invalid_mode")
        if len(self.edges) > 128 or len(self.origins) > 128 or len(self.services) > 128:
            raise ValueError("configuration_limit")
        names = [edge["name"] for edge in self.edges]
        if len(set(names)) != len(names) or set(names) & (set(self.services) | set(self.origins)):
            raise ValueError("name_collision")
        for name in names + list(self.origins) + list(self.services):
            if not LABEL.fullmatch(name) or name.startswith(("route-", "origin-")):
                raise ValueError("invalid_label")
        if any(len(s) > 57 for s in self.services) or any(len(s) > 56 for s in self.origins):
            raise ValueError("internal_label_limit")
        if any(not isinstance(origin, str) or not LABEL.fullmatch(origin) for origin in self.services.values()):
            raise ValueError("invalid_service_origin")
        for node in self.edges + list(self.origins.values()):
            for family, version in (("ipv4", 4), ("ipv6", 6)):
                if node.get(family) is not None and ipaddress.ip_address(node[family]).version != version:
                    raise ValueError("address_family")
        for edge in self.edges:
            number(edge["weight"], low=1, high=256)
            if type(edge["weight"]) is not int:
                raise ValueError("weight_requires_integer")
            if not self.haproxy and not edge.get("ipv4") and not (config.get("probe") and edge.get("host")):
                raise ValueError("metrics_requires_ipv4")
        if not self.haproxy and sum(edge["weight"] for edge in self.edges) > 256:
            raise ValueError("weighted_record_limit")
        self.max_age = number(config.get("max_age", 20), low=1, high=120)
        self.recovery = int(number(config.get("recovery_successes", 3), low=1, high=20))
        self.slow_start = number(config.get("slow_start", 60), low=1, high=600)
        self.ttl = int(number(config.get("ttl", 30), low=1, high=300))
        self.bypass = set(config.get("origin_bypass_services", []))
        if any(self.services.get(s) not in self.origins for s in self.bypass):
            raise ValueError("unknown_bypass_origin")
        self.apex_origin = config.get("apex_origin")
        if self.apex_origin is not None and self.apex_origin not in self.origins:
            raise ValueError("unknown_apex_origin")
        self.admissions = {(e["name"], f): Admission() for e in self.edges for f in FAMILIES}
        self.haproxy_admissions = {(e["name"], f): HaproxyAdmission() for e in self.edges for f in FAMILIES}
        self.state_file = config.get("state_file")
        self.state_max_age = number(config.get("state_max_age", 90), low=30, high=600)
        self.route_domain = config.get("route_domain", "").lower().rstrip(".")
        self.route_hosts = set(config.get("route_hosts", {}).values())
        self.known_edge_names = set(config.get("known_nodes", names))
        if not set(names) <= self.known_edge_names:
            raise ValueError("unknown_configured_edge")
        self.state = {"valid": not self.haproxy, "reason": "disabled", "force_origin": True,
                      "nodes": {}, "load": {}, "routes": set()}
        self.quality_config = config.get("quality", {}) if self.haproxy else {}
        self.quality_values = {}
        self.quality_updated_at = 0
        self.quality_stale = bool(self.haproxy)
        self.quality_max_age = number(config.get("quality_max_age", 180), low=1, high=1800)
        self.quality_regions = []
        cidrs = self.quality_config.get("cidrs", {})
        if not isinstance(cidrs, dict):
            raise ValueError("quality_cidrs")
        for region, networks in cidrs.items():
            if region not in QUALITY_REGIONS or not isinstance(networks, list):
                raise ValueError("quality_region")
            for value in networks:
                network = ipaddress.ip_network(value, strict=True)
                self.quality_regions.append((region, network))
        self.sample_counts = {
            sample: {result: 0 for result in ("success", "failure", "stale")}
            for sample in ("health", "quality", "state")
        }
        self.snapshot = {"updated_at": None, "expires_at": 0, "nodes": {}}
        self.queries = {}

    def set_state(self, payload, reason="state_read_error"):
        try:
            state = parse_state(
                payload,
                self.known_edge_names,
                self.route_hosts,
                now=self.wall(),
                max_age=self.state_max_age,
            )
        except (TypeError, ValueError, OverflowError):
            with self.lock:
                self.state = {"valid": False, "reason": reason, "force_origin": True,
                              "nodes": {}, "load": {}, "routes": set()}
                self.sample_counts["state"]["failure"] += 1
            return False
        with self.lock:
            self.state = dict(state, valid=True, reason="ok")
            self.sample_counts["state"]["success"] += 1
        return True

    def set_quality(self, values, now=None):
        now = self.monotonic() if now is None else now
        try:
            if not isinstance(values, dict):
                raise ValueError("quality_shape")
            normalized = {}
            for key, value in values.items():
                if (not isinstance(key, tuple) or len(key) != 3 or key[0] not in self.known_edge_names
                        or key[1] not in FAMILIES or key[2] not in QUALITY_REGIONS):
                    raise ValueError("quality_key")
                normalized[key] = number(value, low=0.000001, high=1)
        except (TypeError, ValueError, OverflowError):
            with self.lock:
                self.quality_values = {}
                self.quality_stale = True
                self.sample_counts["quality"]["failure"] += 1
            return False
        with self.lock:
            self.quality_values = normalized
            self.quality_updated_at = now
            self.quality_stale = False
            self.sample_counts["quality"]["success"] += 1
        return True

    def fail_quality(self):
        with self.lock:
            self.quality_values = {}
            self.quality_stale = True
            self.sample_counts["quality"]["failure"] += 1

    def mark_quality_stale(self):
        with self.lock:
            if not self.quality_stale:
                self.quality_stale = True
                self.quality_values = {}
                self.sample_counts["quality"]["stale"] += 1

    def route_active(self, service):
        if not self.haproxy:
            return True
        route = f"{service}.{self.route_domain}" if self.route_domain else ""
        with self.lock:
            return bool(self.state["valid"] and not self.state["force_origin"] and route in self.state["routes"])

    def region_for(self, ecs):
        if not ecs or ecs.get("unknown"):
            return None, 0
        network = ecs["network"]
        matches = [(region, cidr) for region, cidr in self.quality_regions
                   if cidr.version == network.version and network.subnet_of(cidr)]
        if not matches:
            return None, 0
        longest = max(cidr.prefixlen for _, cidr in matches)
        regions = {region for region, cidr in matches if cidr.prefixlen == longest}
        return (next(iter(regions)), longest) if len(regions) == 1 else (None, 0)

    def _load_penalty(self, name, state):
        load = state["load"].get(name)
        if load is None:
            return 1.0
        connections = load["connections"]
        errors = load["errors"]
        connection_penalty = max(0.2, 1 - max(0, connections - 0.8) * 2.5)
        error_penalty = max(0.2, 1 - max(0, errors - 0.02) * 10)
        return connection_penalty * error_penalty

    def _availability(self, history, now, duration):
        samples = [success for stamp, success, _ in history if now - stamp <= duration]
        return sum(samples) / len(samples) if samples else 0.0

    def _jitter(self, history):
        latencies = [latency for _, success, latency in history if success and latency is not None]
        return p95([abs(right - left) for left, right in zip(latencies, latencies[1:])])

    def _update_haproxy(self, probes, now, tick):
        nodes = {}
        for edge in self.edges:
            name = edge["name"]
            for family in FAMILIES:
                state = self.haproxy_admissions[name, family]
                address = edge.get(family)
                sample = probes.get((name, family), {})
                if address is None:
                    ok = False
                    reason = "no_address"
                else:
                    ok = (isinstance(sample, dict) and sample.get("address") == address
                          and sample.get("status") == 200 and sample.get("body_ok") is True
                          and all(type(sample.get(key)) in (int, float) and math.isfinite(sample[key])
                                  and sample[key] >= 0 for key in ("tcp_rtt", "ttfb")))
                    reason = "ok" if ok else "probe_failed"
                latency = sample["tcp_rtt"] + sample["ttfb"] if ok else None
                if address is not None:
                    state.history.append((now, ok, latency))
                    state.history[:] = [entry for entry in state.history if now - entry[0] <= 1800]
                    self.sample_counts["health"]["success" if ok else "failure"] += 1
                if ok:
                    state.failures = 0
                    state.successes += 1
                    state.last_success = tick
                    state.tcp_rtt = sample["tcp_rtt"]
                    state.ttfb = sample["ttfb"]
                    state.status = sample["status"]
                    state.ewma_latency = latency if state.ewma_latency == 0 else 0.25 * latency + 0.75 * state.ewma_latency
                    candidate = max(0.1, min(1, 0.15 / max(0.15, state.ewma_latency)))
                    if state.score == 0 or abs(candidate - state.score) / max(state.score, 0.1) >= 0.1:
                        state.score = candidate if state.score == 0 else 0.8 * state.score + 0.2 * candidate
                    if state.admitted_at is None and state.successes >= 3:
                        state.admitted_at = tick
                    if state.admitted_at is None:
                        reason = "recovering"
                elif address is not None:
                    state.successes = 0
                    state.failures += 1
                    state.status = int(sample.get("status", 0)) if isinstance(sample, dict) else 0
                    if state.failures >= 2:
                        state.admitted_at = None
                        reason = "circuit_open"
                    elif state.admitted_at is None:
                        reason = "recovering"
                    elif tick - state.last_success > self.max_age:
                        reason = "evidence_stale"

                availability_5m = self._availability(state.history, now, 300)
                availability_30m = self._availability(state.history, now, 1800)
                jitter = self._jitter(state.history)
                ramp = 0.0
                if state.admitted_at is not None:
                    ramp = 0.2 + 0.8 * min(1, max(0, (tick - state.admitted_at) / 60))
                fresh = state.last_success > 0 and tick - state.last_success <= self.max_age
                weight = edge["weight"] * state.score * ramp if fresh and state.failures < 2 else 0.0
                if address is None:
                    weight = 0.0
                if reason != state.reason:
                    if reason not in ("ok", "recovering") or tick - state.logged_at >= 30:
                        LOG.info("edge=%s family=%s reason=%s", name, family, reason)
                        state.logged_at = tick
                    state.reason = reason
                nodes.setdefault(name, {})[family] = {
                    "address": address, "weight": weight, "score": state.score,
                    "records": 1 if weight > 0 else 0, "reason": reason,
                    "successes": state.successes, "failures": state.failures,
                    "expires_at": state.last_success + self.max_age if state.last_success else tick,
                    "tcp_rtt": state.tcp_rtt, "ttfb": state.ttfb,
                    "ewma_latency": state.ewma_latency, "jitter_p95": jitter,
                    "availability_5m": availability_5m, "availability_30m": availability_30m,
                    "status": state.status,
                }
        with self.lock:
            self.snapshot = {"updated_at": now, "expires_at": tick + self.max_age, "nodes": nodes}

    def update(self, monitor, metrics, now=None, tick=None, probes=None):
        now = self.wall() if now is None else now
        tick = self.monotonic() if tick is None else tick
        if self.haproxy:
            self._update_haproxy(probes or {}, now, tick)
            return
        nodes = {}
        stalled = self.snapshot["updated_at"] is not None and tick >= self.snapshot["expires_at"]
        for edge in self.edges:
            name = edge["name"]
            if probes is None:
                healthy, monitor_reason, monitor_stamp = monitor_health(monitor, name, now, self.max_age)
                score, metrics_reason, metrics_stamp = performance(metrics.get(name), now, self.max_age)
            for family in FAMILIES:
                state = self.admissions[name, family]
                previous = self.snapshot["nodes"].get(name, {}).get(family, {})
                address = edge.get(family)
                if probes is not None:
                    address, latency = probes.get((name, family), (None, None))
                    ok = address is not None and latency is not None
                    reason = "ok" if ok else "probe_failed"
                    score = min(1, 1 / max(1, latency)) if ok else 0
                    monitor_stamp = metrics_stamp = now
                else:
                    reason = monitor_reason if monitor_reason != "ok" else metrics_reason
                    if not address:
                        reason = "no_address"
                    elif monitor_reason == "ok" and not healthy.get(family):
                        reason = "family_down"
                    ok = bool(address and healthy.get(family) and score > 0)
                if stalled or previous.get("address") != address or (state.successes and tick >= previous.get("expires_at", 0)):
                    state.successes = 0
                    state.admitted_at = None
                    state.score = 0
                expires = tick
                # A repeated bridge snapshot is not a new successful probe.
                advanced = monitor_stamp > state.last_monitor and metrics_stamp > state.last_metrics
                if not ok:
                    state.successes = 0
                    state.admitted_at = None
                    state.score = 0
                else:
                    remaining = min(self.max_age - (now - monitor_stamp), self.max_age - (now - metrics_stamp))
                    expires = tick + min(self.max_age, remaining)
                    if advanced:
                        state.successes = min(self.recovery, state.successes + 1)
                        if state.admitted_at is None and state.successes >= self.recovery:
                            state.admitted_at = tick
                        if state.score == 0:
                            state.score = score
                        elif score < state.score - 0.03:
                            state.score += 0.5 * (score - state.score)
                        elif score > state.score + 0.03:
                            state.score += 0.1 * (score - state.score)
                    if state.admitted_at is None:
                        reason = "recovering"
                state.last_monitor = monitor_stamp
                state.last_metrics = metrics_stamp
                ramp = 0 if state.admitted_at is None else min(1, max(0.05, (tick - state.admitted_at) / self.slow_start))
                weight = edge["weight"] * state.score * ramp if ok else 0
                if reason != state.reason:
                    if reason not in ("ok", "pressure") or tick - state.logged_at >= 30:
                        LOG.info("edge=%s family=%s reason=%s", name, family, reason)
                        state.logged_at = tick
                    state.reason = reason
                nodes.setdefault(name, {})[family] = {
                    "address": address, "weight": weight, "score": state.score,
                    "records": max(1, math.floor(weight + 0.5)) if weight > 0 else 0,
                    "reason": reason, "successes": state.successes, "expires_at": expires,
                }
        with self.lock:
            self.snapshot = {"updated_at": now, "expires_at": tick + self.max_age, "nodes": nodes}

    def status(self):
        with self.lock:
            snapshot = self.snapshot
            tick = self.monotonic()
            stale = tick >= snapshot["expires_at"]
            nodes = {name: {family: dict(value, weight=0 if stale or tick >= value["expires_at"] else value["weight"],
                                         records=0 if stale or tick >= value["expires_at"] else value["records"],
                                         reason="snapshot_stale" if stale else
                                         "evidence_stale" if value["weight"] > 0 and tick >= value["expires_at"] else value["reason"])
                             for family, value in families.items()}
                     for name, families in snapshot["nodes"].items()}
            if self.haproxy:
                for name, families in nodes.items():
                    node_state = self.state["nodes"].get(name, "disabled")
                    reason = (self.state["reason"] if not self.state["valid"] else
                              "force_origin" if self.state["force_origin"] else
                              "node_" + node_state if node_state != "active" else None)
                    if reason is not None:
                        for value in families.values():
                            value["weight"] = 0
                            value["records"] = 0
                            value["reason"] = reason
            status = {"schema": 1, "updated_at": snapshot["updated_at"], "stale": stale,
                      "nodes": nodes, "origin_bypass_services": sorted(self.bypass),
                      "dns_queries": dict(self.queries), "samples": self.sample_counts}
            if self.haproxy:
                quality_stale = self.quality_stale or tick - self.quality_updated_at > self.quality_max_age
                status["state"] = {
                    "valid": self.state["valid"], "reason": self.state["reason"],
                    "force_origin": self.state["force_origin"], "routes": sorted(self.state["routes"]),
                }
                status["quality"] = {
                    "stale": quality_stale, "updated_at": self.quality_updated_at or None,
                    "modifiers": [] if quality_stale else [
                        {"node": key[0], "family": key[1], "region": key[2], "value": value}
                        for key, value in sorted(self.quality_values.items())
                    ],
                }
            return status

    def choose(self, family, only=None, region=None):
        with self.lock:
            snapshot = self.snapshot
            tick = self.monotonic()
            if tick >= snapshot["expires_at"]:
                return []
            if self.haproxy:
                state = self.state
                if not state["valid"] or state["force_origin"]:
                    return []
                quality_stale = self.quality_stale or tick - self.quality_updated_at > self.quality_max_age
                candidates = []
                total = 0.0
                for name, families in snapshot["nodes"].items():
                    value = families[family]
                    if (state["nodes"].get(name) != "active" or (only is not None and only != name)
                            or value["weight"] <= 0 or tick >= value["expires_at"]):
                        continue
                    weight = value["weight"] * self._load_penalty(name, state)
                    if region is not None and not quality_stale:
                        weight *= self.quality_values.get((name, family, region), 1.0)
                    if weight > 0:
                        total += weight
                        candidates.append((total, value["address"]))
                if not candidates:
                    return []
                selection = self.rng.random() * total
                return [next(address for ceiling, address in candidates if selection < ceiling)]
            candidates = [families[family] for name, families in snapshot["nodes"].items()
                          if (only is None or only == name) and families[family]["weight"] > 0
                          and tick < families[family]["expires_at"]]
            addresses = []
            for node in candidates:
                addresses.extend([node["address"]] * node["records"])
            self.rng.shuffle(addresses)
            return addresses

    def count(self, outcome):
        with self.lock:
            self.queries[outcome] = self.queries.get(outcome, 0) + 1


def fetch_json(host, port, path, deadline, socket_timeout):
    """Fixed-IP, no proxy/redirect HTTP fetch; bounded bytes and poll deadline."""
    remaining = deadline - time.monotonic()
    if remaining <= 0:
        return None
    conn = http.client.HTTPConnection(host, port, timeout=min(socket_timeout, remaining))
    timer = None
    try:
        conn.request("GET", path, headers={"Connection": "close", "Accept": "application/json"})
        sock = conn.sock
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            return None

        def expire():
            try:
                sock.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass

        # Interrupt even slow-drip HTTP headers at the absolute poll deadline.
        timer = threading.Timer(remaining, expire)
        timer.daemon = True
        timer.start()
        response = conn.getresponse()
        if response.status != 200:
            return None
        parts = []
        size = 0
        while True:
            if response.isclosed():
                break
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                return None
            # Keep the socket reference: Connection: close detaches conn.sock.
            sock.settimeout(min(socket_timeout, remaining))
            part = response.read1(min(65536, MAX_BODY + 1 - size))
            if not part:
                break
            size += len(part)
            if size > MAX_BODY:
                return None
            parts.append(part)
        result = json.loads(b"".join(parts), object_pairs_hook=json_object, parse_constant=reject_constant)
        return result if isinstance(result, dict) else None
    except (OSError, ValueError, http.client.HTTPException, AttributeError):
        return None
    finally:
        if timer is not None:
            timer.cancel()
        conn.close()


def probe_edge(host, family, probe, context, deadline, timeout):
    """Resolve the machine, not the CDN alias. Verify the application through its real SNI."""
    af = socket.AF_INET if family == "ipv4" else socket.AF_INET6
    started = time.monotonic()
    deadline = min(deadline, started + timeout)

    def remaining():
        left = deadline - time.monotonic()
        if left <= 0:
            raise TimeoutError
        return left

    addresses = socket.getaddrinfo(host, probe["port"], af, socket.SOCK_STREAM)
    for result in addresses:
        address = result[4][0]
        try:
            if not ipaddress.ip_address(address).is_global:
                continue
            with socket.create_connection((address, probe["port"]), timeout=remaining()) as sock:
                sock.settimeout(remaining())
                with context.wrap_socket(sock, server_hostname=probe["host"]) as tls:
                    tls.settimeout(remaining())
                    tls.sendall((f"GET {probe['path']} HTTP/1.1\r\nHost: {probe['host']}\r\n"
                                 "Connection: close\r\nAccept: application/json\r\n\r\n").encode("ascii"))
                    # A wildcard certificate or a local Traefik 404 alone cannot admit an edge.
                    with http.client.HTTPResponse(tls) as response:
                        response.begin()
                        if response.status != 200:
                            continue
                        tls.settimeout(remaining())
                        body = response.read(65537)
                        if len(body) > 65536:
                            continue
                        versions = json.loads(body).get("versions")
                        if not isinstance(versions, list) or not any(
                            isinstance(v, str) and v.startswith("v1.") for v in versions
                        ):
                            continue
            remaining()
            return address, time.monotonic() - started
        except (OSError, ValueError, http.client.HTTPException, AttributeError, TimeoutError, ssl.SSLError):
            if time.monotonic() >= deadline:
                break
    return None, None


def probe_haproxy(address, family, probe, context, deadline, timeout):
    """Probe the pinned ingress address while validating the service's real SNI."""
    if not address:
        return None
    af = socket.AF_INET if family == "ipv4" else socket.AF_INET6
    peer = (address, probe["port"]) if family == "ipv4" else (address, probe["port"], 0, 0)
    started = time.monotonic()
    deadline = min(deadline, started + timeout)

    def remaining():
        left = deadline - time.monotonic()
        if left <= 0:
            raise TimeoutError
        return left

    sock = socket.socket(af, socket.SOCK_STREAM)
    tls = None
    timer = None
    try:
        sock.settimeout(remaining())
        sock.connect(peer)
        connected = time.monotonic()

        def expire():
            for connection in (tls, sock):
                if connection is not None:
                    try:
                        connection.shutdown(socket.SHUT_RDWR)
                    except OSError:
                        pass

        timer = threading.Timer(remaining(), expire)
        timer.daemon = True
        timer.start()
        sock.settimeout(remaining())
        tls_started = time.monotonic()
        tls = context.wrap_socket(sock, server_hostname=probe["host"])
        tls.settimeout(remaining())
        tls.sendall((f"GET {probe['path']} HTTP/1.1\r\nHost: {probe['host']}\r\n"
                     "Connection: close\r\nAccept: application/json\r\n\r\n").encode("ascii"))
        with http.client.HTTPResponse(tls) as response:
            response.begin()
            ttfb = time.monotonic() - tls_started
            body = response.read(65537) if response.status == 200 else b""
            body_ok = False
            if response.status == 200 and len(body) <= 65536:
                try:
                    result = json.loads(body, object_pairs_hook=json_object, parse_constant=reject_constant)
                    body_ok = isinstance(result, dict) and result == {"status": "ok"}
                except (TypeError, ValueError):
                    pass
            remaining()
            return {"address": address, "tcp_rtt": connected - started, "ttfb": ttfb,
                    "status": response.status, "body_ok": body_ok}
    except (OSError, ValueError, http.client.HTTPException, AttributeError, TimeoutError, ssl.SSLError):
        return {"address": address, "tcp_rtt": 0.0, "ttfb": 0.0, "status": 0, "body_ok": False}
    finally:
        if timer is not None:
            timer.cancel()
        if tls is not None:
            tls.close()
        else:
            sock.close()


class Sampler:
    def __init__(self, scheduler, stop, fetch=fetch_json, quality_sample=None):
        self.scheduler = scheduler
        self.stop = stop
        self.fetch = fetch
        self.probe = scheduler.config.get("probe")
        if self.probe:
            self.context = ssl.create_default_context()
        self.executor = ThreadPoolExecutor(max_workers=8 if self.probe else 4, thread_name_prefix="health")
        self.pending = {}
        self.quality_executor = ThreadPoolExecutor(max_workers=1, thread_name_prefix="quality")
        self.quality_sample = quality_sample
        self.quality_future = None
        self.quality_logged_at = -math.inf
        if scheduler.haproxy and self.quality_sample is None:
            try:
                import quality

                self.quality_sample = quality.sample
            except (ImportError, AttributeError):
                self._quality_warning("quality_module_missing")
        if scheduler.haproxy and self.quality_sample is not None:
            self.quality_future = self.quality_executor.submit(
                self.quality_sample, scheduler.quality_config, self.fetch
            )

    def _quality_warning(self, reason):
        now = time.monotonic()
        if now - self.quality_logged_at >= 60:
            LOG.warning("sample=quality result=%s", reason)
            self.quality_logged_at = now

    def _quality_tick(self):
        if not self.scheduler.haproxy:
            return
        if self.quality_future is not None and self.quality_future.done():
            future, self.quality_future = self.quality_future, None
            try:
                if not self.scheduler.set_quality(future.result()):
                    self._quality_warning("malformed")
            except Exception:
                self.scheduler.fail_quality()
                self._quality_warning("error")
        if self.scheduler.quality_updated_at and self.scheduler.monotonic() - self.scheduler.quality_updated_at > self.scheduler.quality_max_age:
            self.scheduler.mark_quality_stale()
            self._quality_warning("stale")
        if self.quality_future is None and self.quality_sample is not None:
            self.quality_future = self.quality_executor.submit(
                self.quality_sample, self.scheduler.quality_config, self.fetch
            )

    def _read_state(self):
        if not self.scheduler.haproxy:
            return
        try:
            with open(self.scheduler.state_file, "rb") as source:
                data = source.read(MAX_STATE + 1)
            if len(data) > MAX_STATE:
                raise ValueError("state_too_large")
            payload = json.loads(data, object_pairs_hook=json_object, parse_constant=reject_constant)
            self.scheduler.set_state(payload, "state_malformed")
        except (OSError, TypeError, ValueError):
            self.scheduler.set_state(None, "state_unavailable")

    def poll(self):
        cfg = self.scheduler.config
        self._read_state()
        self._quality_tick()
        deadline = time.monotonic() + cfg.get("poll_budget", 3)
        if self.scheduler.haproxy:
            jobs = {(edge["name"], family): (edge.get(family), family, self.probe, self.context)
                    for edge in self.scheduler.edges for family in FAMILIES if edge.get(family)}
        elif self.probe:
            jobs = {(edge["name"], family): (edge["host"], family, self.probe, self.context)
                    for edge in self.scheduler.edges for family in FAMILIES}
        else:
            jobs = {"monitor": ("127.0.0.1", 8087, "/publish/CrStates")}
            jobs.update({e["name"]: (e["ipv4"], 80, "/_astats") for e in self.scheduler.edges})
        current = {}
        for name, args in jobs.items():
            previous = self.pending.get(name)
            if previous is not None and not previous.done():
                continue
            probe = probe_haproxy if self.scheduler.haproxy else probe_edge if self.probe else self.fetch
            current[name] = self.executor.submit(probe,
                                                 *args, deadline, cfg.get("http_timeout", 1))
            self.pending[name] = current[name]
        if current:
            wait(current.values(), timeout=max(0, deadline - time.monotonic()))
        values = {}
        for name, future in current.items():
            if future.done() and not future.cancelled():
                try:
                    values[name] = future.result()
                except Exception:
                    values[name] = (None, None) if self.probe else None
            else:
                future.cancel()
        if self.probe:
            self.scheduler.update(None, {}, probes=values)
        else:
            self.scheduler.update(values.get("monitor"), values)

    def run(self):
        try:
            while not self.stop.is_set():
                started = time.monotonic()
                self.poll()
                self.stop.wait(max(0.1, self.scheduler.config.get("poll_interval", 5) - (time.monotonic() - started)))
        finally:
            self.executor.shutdown(wait=False, cancel_futures=True)
            self.quality_executor.shutdown(wait=False, cancel_futures=True)


class Authority:
    def __init__(self, scheduler):
        self.scheduler = scheduler
        self.zone = scheduler.zone
        self.nameservers = [name.rstrip(".") + "." for name in scheduler.config["nameservers"]]
        if not 1 <= len(self.nameservers) <= 8:
            raise ValueError("nameserver_limit")

    def soa(self):
        return RR(self.zone, QTYPE.SOA, ttl=self.scheduler.ttl,
                  rdata=SOA(self.nameservers[0], self.scheduler.config["admin"].rstrip(".") + ".",
                            (1, 300, 60, 86400, self.scheduler.ttl)))

    def resolve(self, request, region=None):
        reply = request.reply(ra=0, aa=1)
        reply.header.ad = 0
        reply.header.cd = 0
        outcome = "nodata"
        if request.header.opcode != 0:
            reply.header.rcode = RCODE.NOTIMP
            reply.header.aa = 0
            return reply, "refused"
        if len(request.questions) != 1 or request.header.qr:
            reply.header.rcode = RCODE.FORMERR
            reply.header.aa = 0
            return reply, "refused"
        question = request.q
        name = str(question.qname).lower()
        if question.qclass != 1 or not (name == self.zone or name.endswith("." + self.zone)):
            reply.header.rcode = RCODE.REFUSED
            reply.header.aa = 0
            return reply, "refused"
        label = name[:-len(self.zone)].rstrip(".")
        origin = None
        service = None
        only = None
        direct = False
        if not label:
            origin = self.scheduler.apex_origin
            direct = bool(self.scheduler.config.get("probe"))
        elif label in self.scheduler.services or (label.startswith("route-") and label[6:] in self.scheduler.services):
            service = label if label in self.scheduler.services else label[6:]
            origin = self.scheduler.services[service]
            if origin not in self.scheduler.origins:
                reply.header.rcode = RCODE.SERVFAIL
                return reply, "servfail"
            if label == service:
                target = "route-" + service + "." + self.zone
                reply.add_answer(RR(name, QTYPE.CNAME, ttl=self.scheduler.ttl, rdata=CNAME(target)))
                name = target
                if question.qtype == QTYPE.CNAME:
                    return reply, "alias"
            direct = service in self.scheduler.bypass or (
                self.scheduler.haproxy and not self.scheduler.route_active(service)
            )
        elif label in self.scheduler.origins or (label.startswith("origin-") and label[7:] in self.scheduler.origins):
            origin = label if label in self.scheduler.origins else label[7:]
            direct = True
        elif label in {e["name"] for e in self.scheduler.edges}:
            only = label
        else:
            reply.header.rcode = RCODE.NXDOMAIN
            reply.add_auth(self.soa())
            return reply, "nxdomain"

        if question.qtype == QTYPE.NS and not label:
            for ns in self.nameservers:
                reply.add_answer(RR(self.zone, QTYPE.NS, ttl=self.scheduler.ttl, rdata=NS(ns)))
            return reply, "authority"
        if question.qtype == QTYPE.SOA and not label:
            reply.add_answer(self.soa())
            return reply, "authority"
        if question.qtype not in (QTYPE.A, QTYPE.AAAA):
            reply.add_auth(self.soa())
            return reply, outcome

        family = "ipv4" if question.qtype == QTYPE.A else "ipv6"
        addresses = [] if direct else self.scheduler.choose(family, only, region)
        if addresses:
            outcome = "edge"
        elif origin in self.scheduler.origins:
            address = self.scheduler.origins[origin].get(family)
            addresses = [address] if address else []
            outcome = "origin" if address else "nodata"
        elif only is not None and not next(e for e in self.scheduler.edges if e["name"] == only).get(family):
            outcome = "nodata"
        else:
            reply.rr.clear()
            reply.header.rcode = RCODE.SERVFAIL
            return reply, "servfail"
        if addresses:
            for address in addresses:
                reply.add_answer(RR(name, question.qtype, ttl=self.scheduler.ttl,
                                     rdata=A(address) if family == "ipv4" else AAAA(address)))
        else:
            reply.add_auth(self.soa())
        return reply, outcome

    def packet(self, data, tcp=False):
        try:
            request = DNSRecord.parse(data)
            options = [record for record in request.ar if record.rtype == QTYPE.OPT]
            ecs = None
            ecs_response = None
            region = None
            ecs_error = False
            if len(options) > 1:
                reply = request.reply(ra=0, aa=0)
                reply.header.rcode = RCODE.FORMERR
                outcome = "malformed"
            elif options and (options[0].ttl >> 16) & 255:
                reply = request.reply(ra=0, aa=0)
                reply.add_ar(RR(".", QTYPE.OPT, rclass=1232, ttl=1 << 24, rdata=[]))
                outcome = "refused"  # EDNS extended RCODE=16 (BADVERS).
            else:
                if options:
                    ecs_options = [option for option in options[0].rdata
                                   if getattr(option, "code", None) == ECS_OPTION]
                    if len(ecs_options) > 1:
                        ecs_error = True
                    elif ecs_options:
                        try:
                            ecs = parse_ecs(ecs_options[0])
                            region, scope = self.scheduler.region_for(ecs)
                            ecs_response = ecs["response"](scope)
                        except (TypeError, ValueError, OverflowError):
                            ecs_error = True
                if ecs_error:
                    reply = request.reply(ra=0, aa=0)
                    reply.header.rcode = RCODE.FORMERR
                    outcome = "malformed"
                else:
                    reply, outcome = self.resolve(request, region)
                if options:
                    reply.add_ar(RR(".", QTYPE.OPT, rclass=1232, ttl=0,
                                    rdata=[ecs_response] if ecs_response is not None else []))
            self.scheduler.count(outcome)
            packed = reply.pack()
            udp_limit = max(512, min(1232, options[0].rclass)) if options else 512
            if not tcp and len(packed) > udp_limit:
                reply.rr.clear()
                reply.auth.clear()
                reply.header.tc = 1
                packed = reply.pack()
            return packed
        except Exception:
            self.scheduler.count("malformed")
            ident = struct.unpack("!H", data[:2])[0] if len(data) >= 2 else 0
            return DNSRecord(DNSHeader(id=ident, qr=1, rcode=RCODE.FORMERR)).pack()


class BoundedThreads(socketserver.ThreadingMixIn):
    daemon_threads = True
    block_on_close = False
    request_queue_size = 64

    def __init__(self, *args, **kwargs):
        self.slots = threading.BoundedSemaphore(32)
        super().__init__(*args, **kwargs)

    def process_request(self, request, client_address):
        if not self.slots.acquire(blocking=False):
            self.shutdown_request(request)
            return
        try:
            super().process_request(request, client_address)
        except Exception:
            self.slots.release()
            raise

    def process_request_thread(self, request, client_address):
        try:
            super().process_request_thread(request, client_address)
        finally:
            self.slots.release()


class TCPServer(BoundedThreads, socketserver.TCPServer):
    allow_reuse_address = True


class UDPServer(BoundedThreads, socketserver.UDPServer):
    max_packet_size = 4096


class DNSHandler(socketserver.BaseRequestHandler):
    def handle(self):
        authority = self.server.authority
        if isinstance(self.request, tuple):
            data, sock = self.request
            sock.sendto(authority.packet(data), self.client_address)
            return
        self.request.settimeout(2)
        try:
            for _ in range(16):
                header = self.read_exact(2)
                if not header:
                    return
                size = struct.unpack("!H", header)[0]
                if not 12 <= size <= 4096:
                    return
                data = self.read_exact(size)
                if data is None:
                    return
                answer = authority.packet(data, tcp=True)
                self.request.sendall(struct.pack("!H", len(answer)) + answer)
        except OSError:
            return

    def read_exact(self, size):
        data = bytearray()
        deadline = time.monotonic() + 2
        while len(data) < size:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                return None
            self.request.settimeout(remaining)
            part = self.request.recv(size - len(data))
            if not part:
                return None
            data.extend(part)
        return bytes(data)


class StatusHandler(BaseHTTPRequestHandler):
    def setup(self):
        super().setup()
        self.connection.settimeout(2)

    def do_GET(self):
        status = self.server.scheduler.status()
        if self.path == "/status":
            body = json.dumps(status, allow_nan=False).encode()
            content_type = "application/json"
        elif self.path == "/metrics":
            lines = [f"atc_dns_snapshot_stale {int(status['stale'])}"]
            for name, families in status["nodes"].items():
                for family, value in families.items():
                    lines.append(f'atc_dns_edge_weight{{node="{name}",family="{family}"}} {value["weight"]:.6f}')
                    lines.append(f'atc_dns_edge_records{{node="{name}",family="{family}"}} {value["records"]}')
                    if self.server.scheduler.haproxy:
                        for metric, key in (("atc_dns_edge_tcp_rtt_seconds", "tcp_rtt"),
                                            ("atc_dns_edge_ttfb_seconds", "ttfb"),
                                            ("atc_dns_edge_latency_ewma_seconds", "ewma_latency"),
                                            ("atc_dns_edge_jitter_p95_seconds", "jitter_p95")):
                            lines.append(f'{metric}{{node="{name}",family="{family}"}} {value[key]:.6f}')
                        for window, key in (("5m", "availability_5m"), ("30m", "availability_30m")):
                            lines.append(f'atc_dns_edge_availability_ratio{{node="{name}",family="{family}",window="{window}"}} {value[key]:.6f}')
                        lines.append(f'atc_dns_edge_probe_status{{node="{name}",family="{family}"}} {value["status"]}')
            for sample, counts in sorted(status["samples"].items()):
                for result, count in sorted(counts.items()):
                    lines.append(f'atc_dns_sample_{result}_total{{sample="{sample}"}} {count}')
            if self.server.scheduler.haproxy:
                lines.append(f"atc_dns_quality_snapshot_stale {int(status['quality']['stale'])}")
                for modifier in status["quality"]["modifiers"]:
                    lines.append(
                        f'atc_dns_quality_modifier{{node="{modifier["node"]}",family="{modifier["family"]}",region="{modifier["region"]}"}} {modifier["value"]:.6f}'
                    )
            for result, count in sorted(status["dns_queries"].items()):
                lines.append(f'atc_dns_queries_total{{result="{result}"}} {count}')
            body = ("\n".join(lines) + "\n").encode()
            content_type = "text/plain; version=0.0.4"
        else:
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


def servers(scheduler, dns_port, status_port):
    authority = Authority(scheduler)
    udp = UDPServer(("127.0.0.1", dns_port), DNSHandler)
    try:
        tcp = TCPServer(("127.0.0.1", udp.server_address[1]), DNSHandler)
        status = TCPServer(("127.0.0.1", status_port), StatusHandler)
    except Exception:
        udp.server_close()
        if "tcp" in locals():
            tcp.server_close()
        raise
    udp.authority = tcp.authority = authority
    status.scheduler = scheduler
    status.slots = threading.BoundedSemaphore(8)
    return udp, tcp, status


def main():
    logging.basicConfig(level=logging.INFO, format="%(message)s")
    with open(sys.argv[1], encoding="utf-8") as source:
        config = json.load(source, object_pairs_hook=json_object, parse_constant=reject_constant)
    scheduler = Scheduler(config)
    stop = threading.Event()
    signal.signal(signal.SIGTERM, lambda *_: stop.set())
    signal.signal(signal.SIGINT, lambda *_: stop.set())
    listeners = servers(scheduler, config["dns_port"], config["status_port"])
    for server in listeners:
        threading.Thread(target=server.serve_forever, daemon=True).start()
    threading.Thread(target=Sampler(scheduler, stop).run, daemon=True).start()
    LOG.info("reason=startup_closed dns=127.0.0.1:%s status=127.0.0.1:%s", config["dns_port"], config["status_port"])
    stop.wait()
    for server in listeners:
        server.shutdown()
        server.server_close()


if __name__ == "__main__":
    main()
