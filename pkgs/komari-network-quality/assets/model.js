"use strict";

const net = require("net");
const carriers = ["telecom", "unicom", "mobile", "test"];
const directions = ["mainland_to_node", "node_to_mainland"];
const windows = {
  "1h": [1, 0],
  "6h": [6, 300],
  "24h": [24, 900],
  "7d": [168, 3600],
  "30d": [720, 14400],
};
const portMin = 49152;
const portMax = 49215;
const interval = 300000;
const sampleTimeout = 3000;
const initial = require("./registry.json");

function integer(value, min, max) {
  return Number.isSafeInteger(value) && value >= min && value <= max;
}

function id(value) {
  return typeof value === "string" && /^[a-z0-9][a-z0-9-]{0,39}$/.test(value);
}

function uuid(value) {
  return (
    typeof value === "string" &&
    /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(value)
  );
}

function sha256(value) {
  return typeof value === "string" && /^[0-9a-f]{64}$/.test(value);
}

function publicAddress(value, family) {
  if (
    typeof value !== "string" ||
    value.includes("%") ||
    net.isIP(value) !== family
  )
    return false;
  if (family === 4) {
    const [a, b, c] = value.split(".").map(Number);
    return !(
      a === 0 ||
      a === 10 ||
      (a === 100 && b >= 64 && b <= 127) ||
      a === 127 ||
      (a === 169 && b === 254) ||
      (a === 172 && b >= 16 && b <= 31) ||
      (a === 192 &&
        (b === 168 ||
          (b === 0 && (c === 0 || c === 2)) ||
          (b === 88 && c === 99))) ||
      (a === 198 && (b === 18 || b === 19 || (b === 51 && c === 100))) ||
      (a === 203 && b === 0 && c === 113) ||
      a >= 224
    );
  }
  if (family !== 6 || value.includes(".")) return false;
  const [a, b] = value.split(":").map((part) => parseInt(part || "0", 16));
  return (
    a >= 0x2000 &&
    a < 0x4000 &&
    a !== 0x2002 &&
    !(a === 0x2001 && (b < 0x200 || b === 0xdb8)) &&
    !(a === 0x3fff && b < 0x1000)
  );
}

function label(value) {
  return (
    typeof value === "string" &&
    value.trim() === value &&
    value.length > 0 &&
    value.length <= 48 &&
    !/[\x00-\x1f\x7f]/.test(value)
  );
}

function registry(value, old = initial) {
  if (
    !value ||
    value.version !== 1 ||
    !Array.isArray(value.probes) ||
    value.probes.length > 128 ||
    !Array.isArray(value.targets) ||
    value.targets.length > 128
  )
    throw Error("invalid registry");
  if (old && old.version !== 1) throw Error("invalid previous registry");
  const probes = new Map();
  const nodes = new Set();
  const certs = new Set();
  const ips = new Set();
  for (const p of value.probes) {
    if (
      !p ||
      !id(p.id) ||
      probes.has(p.id) ||
      (p.node !== null && (!uuid(p.node) || nodes.has(p.node))) ||
      !sha256(p.cert_sha256) ||
      certs.has(p.cert_sha256) ||
      !sha256(p.job_key_sha256) ||
      typeof p.paused !== "boolean" ||
      (p.node !== null && !label(p.node_name)) ||
      (p.node === null && p.node_name != null) ||
      (p.ipv4 !== null && (!publicAddress(p.ipv4, 4) || ips.has(p.ipv4))) ||
      (p.ipv6 !== null && (!publicAddress(p.ipv6, 6) || ips.has(p.ipv6))) ||
      (p.ipv4 === null && p.ipv6 === null && !p.paused)
    )
      throw Error("invalid or duplicate probe");
    probes.set(p.id, {
      id: p.id,
      node: p.node,
      node_name: p.node_name || null,
      ipv4: p.ipv4,
      ipv6: p.ipv6,
      cert_sha256: p.cert_sha256,
      job_key_sha256: p.job_key_sha256,
      paused: p.paused,
    });
    if (p.node) nodes.add(p.node);
    certs.add(p.cert_sha256);
    if (p.ipv4) ips.add(p.ipv4);
    if (p.ipv6) ips.add(p.ipv6);
  }
  const targets = new Map();
  const assigned = new Set();
  for (const t of value.targets) {
    if (
      !t ||
      !id(t.id) ||
      targets.has(t.id) ||
      !label(t.province) ||
      !label(t.city) ||
      !carriers.includes(t.carrier) ||
      typeof t.enabled !== "boolean" ||
      (t.probe_id !== null &&
        (!probes.has(t.probe_id) ||
          probes.get(t.probe_id).node ||
          assigned.has(t.probe_id))) ||
      (t.enabled && t.probe_id === null)
    )
      throw Error("invalid or duplicate carrier target");
    if (t.probe_id) assigned.add(t.probe_id);
    targets.set(t.id, {
      id: t.id,
      province: t.province,
      city: t.city,
      carrier: t.carrier,
      probe_id: t.probe_id,
      enabled: t.enabled,
    });
  }
  for (const t of old.targets) {
    const next = targets.get(t.id);
    if (
      !next ||
      ["province", "city", "carrier"].some((field) => next[field] !== t[field])
    ) {
      throw Error("target identities are immutable; disable unused targets");
    }
  }
  return {
    version: 1,
    probes: Array.from(probes.values()),
    targets: Array.from(targets.values()),
  };
}

function result(raw, job, now) {
  if (!raw || typeof raw !== "object") throw Error("missing result object");
  if (raw.version !== 1) throw Error("invalid result version");
  if (raw.id !== job.id) throw Error("result task ID mismatch");
  if (raw.nonce !== job.nonce) throw Error("result task nonce mismatch");
  if (
    !integer(
      raw.measured_at,
      job.issued_at - 5000,
      Math.min(now + 5000, job.deadline),
    )
  )
    throw Error("result measurement time is out of lease");
  if (!integer(raw.duration_ms, 0, job.deadline - job.issued_at))
    throw Error("result duration is out of lease");
  if (!Array.isArray(raw.samples)) throw Error("result samples missing");
  const path = (value) => {
    if (
      !value ||
      !publicAddress(value.source_public_ip, job.address_family) ||
      !publicAddress(value.destination_public_ip, job.address_family) ||
      value.source_public_ip !== job.source.ip ||
      value.destination_public_ip !== job.destination.ip ||
      value.address_family !== job.address_family ||
      !/^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,14}$/.test(value.source_interface) ||
      value.path_validation !== "public" ||
      !integer(value.route_table, 1, 0xffffffff) ||
      value.route_table === 255
    )
      throw Error("unverified sample path");
    return {
      source_public_ip: value.source_public_ip,
      destination_public_ip: value.destination_public_ip,
      address_family: value.address_family,
      source_interface: value.source_interface,
      path_validation: value.path_validation,
      route_table: value.route_table,
    };
  };
  const base = {
    version: 1,
    id: raw.id,
    nonce: raw.nonce,
    measured_at: raw.measured_at,
    duration_ms: raw.duration_ms,
    status: raw.status,
    samples: [],
  };
  if (raw.status === "non_public_path" || raw.status === "unavailable") {
    if (raw.samples.length !== 0 || raw.benchmark != null || raw.route != null)
      throw Error("failed job must not contain samples");
    return base;
  }
  if (raw.status !== "measured") throw Error("invalid result status");
  if (job.kind === "benchmark") {
    const b = raw.benchmark;
    if (
      raw.samples.length ||
      raw.route != null ||
      !b ||
      b.timing !== "ack-v1" ||
      !integer(b.upload_us, 1, 50000000) ||
      !integer(b.download_us, 1, 50000000) ||
      b.bytes !== job.payload_bytes ||
      !integer(b.rtt_us, 1, 10000000) ||
      b.upload_us + b.download_us + b.rtt_us >= (raw.duration_ms + 1) * 1000
    )
      throw Error("invalid benchmark");
    base.benchmark = {
      timing: b.timing,
      upload_us: b.upload_us,
      download_us: b.download_us,
      bytes: b.bytes,
      rtt_us: b.rtt_us,
      path: path(b.path),
    };
    return base;
  }
  if (job.kind === "route") {
    const route = raw.route;
    if (
      raw.samples.length ||
      raw.benchmark != null ||
      !route ||
      route.tool !== "traceroute" ||
      route.target !== job.destination.ip ||
      route.address_family !== job.address_family ||
      typeof route.completed !== "boolean" ||
      !Array.isArray(route.hops) ||
      route.hops.length < 1 ||
      route.hops.length > 24 ||
      typeof route.raw !== "string" ||
      route.raw.length > 131072
    )
      throw Error("invalid route snapshot");
    const hops = route.hops.map((hop, index) => {
      if (
        !hop ||
        !integer(hop.index, 1, 24) ||
        !Array.isArray(hop.rtt_us) ||
        hop.rtt_us.length > 3 ||
        !hop.rtt_us.every((value) => integer(value, 0, 60000000)) ||
        !integer(hop.timeouts, 0, 3) ||
        hop.rtt_us.length + hop.timeouts !== 3 ||
        hop.response_rate !== hop.rtt_us.length / 3 ||
        hop.rtt_us.length > 0 !== (hop.address != null) ||
        (index > 0 && hop.index <= route.hops[index - 1].index) ||
        (hop.address != null &&
          (typeof hop.address !== "string" ||
            net.isIP(hop.address) !== job.address_family))
      ) {
        throw Error(
          `invalid route hop ${index + 1}: index=${String(hop && hop.index)} rtt_array=${Array.isArray(hop && hop.rtt_us)} timeouts=${String(hop && hop.timeouts)} response_rate=${String(hop && hop.response_rate)} address_family=${String(hop && hop.address ? net.isIP(hop.address) : 0)}`,
        );
      }
      return {
        index: hop.index,
        address: hop.address || null,
        rtt_us: hop.rtt_us,
        timeouts: hop.timeouts,
        response_rate: hop.response_rate,
      };
    });
    if (route.completed !== (hops[hops.length - 1].address === route.target))
      throw Error("route endpoint mismatch");
    base.route = {
      tool: route.tool,
      target: route.target,
      address_family: route.address_family,
      completed: route.completed,
      hops,
      raw: route.raw,
      path: path(route.path),
    };
    return base;
  }
  if (
    raw.samples.length !== job.sample_count ||
    raw.benchmark != null ||
    raw.route != null
  )
    throw Error("invalid sample count");
  base.samples = raw.samples.map((s) => {
    if (
      !s ||
      ![
        "received",
        "timeout",
        "connection_error",
        "protocol_error",
        "invalid_response",
      ].includes(s.outcome) ||
      (s.outcome === "received"
        ? !integer(s.rtt_us, 1, sampleTimeout * 1000)
        : s.rtt_us !== null)
    ) {
      throw Error("invalid sample");
    }
    return { outcome: s.outcome, rtt_us: s.rtt_us, path: path(s.path) };
  });
  return base;
}

function statistics(batches) {
  const times = [];
  let sent = 0,
    timeouts = 0,
    connectionErrors = 0,
    protocolErrors = 0,
    invalidResponses = 0;
  let variation = 0,
    pairs = 0;
  for (const batch of batches) {
    let previous = null;
    for (const [outcome, rtt] of batch) {
      sent++;
      if (outcome === "received") {
        times.push(rtt);
        if (previous !== null) {
          variation += Math.abs(rtt - previous);
          pairs++;
        }
        previous = rtt;
      } else {
        previous = null;
        if (outcome === "timeout") timeouts++;
        if (outcome === "connection_error") connectionErrors++;
        if (outcome === "protocol_error") protocolErrors++;
        if (outcome === "invalid_response") invalidResponses++;
      }
    }
  }
  times.sort((a, b) => a - b);
  const n = times.length;
  const ms = (us) => us / 1000;
  return {
    sent,
    received: n,
    timeouts,
    connection_errors: connectionErrors,
    protocol_errors: protocolErrors,
    invalid_responses: invalidResponses,
    loss_percent: null,
    connection_failure_percent: sent
      ? ((timeouts + connectionErrors) * 100) / sent
      : null,
    min_ms: n ? ms(times[0]) : null,
    max_ms: n ? ms(times[n - 1]) : null,
    mean_ms: n ? ms(times.reduce((a, b) => a + b, 0) / n) : null,
    p50_ms: n
      ? ms((times[Math.floor(n / 2)] + times[Math.floor((n - 1) / 2)]) / 2)
      : null,
    p95_ms: n ? ms(times[Math.ceil(0.95 * n) - 1]) : null,
    jitter_ms: pairs ? ms(variation / pairs) : null,
  };
}

module.exports = {
  initial,
  registry,
  publicAddress,
  result,
  statistics,
  directions,
  windows,
  uuid,
  integer,
  id,
  sha256,
  interval,
  portMin,
  portMax,
};
