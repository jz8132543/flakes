"use strict";

const crypto = require("crypto");
const m = require("./model.js");
const leaseMs = 50000;
const staleMs = 30000;

function scheduler(data, initial, clock = Date.now) {
  let registry = initial;
  let serial = data.read("serial.json", 0);
  if (!m.integer(serial, 0, Number.MAX_SAFE_INTEGER - 1))
    throw Error("invalid job sequence");
  const seen = new Map(),
    jobs = new Map(),
    next = new Map();
  const manualRequests = new Map();
  let cursor = 0;

  function replace(value) {
    registry = m.registry(value, registry);
    seen.clear();
    jobs.clear();
    manualRequests.clear();
    next.clear();
  }

  function active(probe, family, now) {
    const heartbeat = seen.get(probe.id);
    return (
      !probe.paused &&
      Boolean(
        heartbeat &&
        heartbeat.at >= now - staleMs &&
        heartbeat.families.includes(family),
      )
    );
  }

  function pair(node, target, direction, family, kind, now) {
    const overseas = registry.probes.find((p) => p.node === node);
    const mainland = registry.probes.find((p) => p.id === target.probe_id);
    if (
      !overseas ||
      !mainland ||
      !target.enabled ||
      ![overseas, mainland].every((p) => active(p, family, now))
    )
      return null;
    const [source, destination] =
      direction === "node_to_mainland"
        ? [overseas, mainland]
        : [mainland, overseas];
    if (
      kind === "benchmark" &&
      !(seen.get(source.id).benchmark && seen.get(destination.id).benchmark)
    )
      return null;
    return {
      version: 1,
      protocol: "tcp",
      kind,
      node,
      target_id: target.id,
      carrier: target.carrier,
      province: target.province,
      direction,
      address_family: family,
      sample_count: kind === "latency" ? 5 : 0,
      payload_profile:
        kind === "latency"
          ? "tcp-connect"
          : kind === "benchmark"
            ? "tcp-throughput"
            : "traceroute",
      payload_bytes: kind === "benchmark" ? 4194304 : 0,
      interval_ms: 1000,
      source: { probe_id: source.id, ip: source[`ipv${family}`] },
      destination: {
        probe_id: destination.id,
        ip: destination[`ipv${family}`],
      },
    };
  }

  function expire(now) {
    for (const [id, { job }] of jobs) if (job.deadline <= now) jobs.delete(id);
    for (const [key, request] of manualRequests)
      if (request.deadline <= now) manualRequests.delete(key);
  }

  function schedule(probe, now) {
    if (jobs.size >= 8) return null;
    const busy = new Set();
    for (const { job } of jobs.values()) {
      busy.add(job.source.probe_id);
      busy.add(job.destination.probe_id);
    }
    if (busy.has(probe.id)) return null;
    const eligible = (job) =>
      job &&
      job.destination.probe_id === probe.id &&
      !busy.has(job.source.probe_id);
    let assignment = null;
    if (
      !Array.from(jobs.values()).some(
        ({ job }) => job.kind === "benchmark" || job.kind === "route",
      )
    ) {
      for (const [key, request] of manualRequests) {
        const target = registry.targets.find((t) => t.id === request.target_id);
        const job = pair(
          request.node,
          target,
          request.direction,
          request.family,
          request.kind,
          now,
        );
        const sourceReady =
          job &&
          job.source.probe_id === probe.id &&
          !busy.has(job.destination.probe_id);
        if (request.kind === "benchmark" ? !eligible(job) : !sourceReady)
          continue;
        manualRequests.delete(key);
        assignment = job;
        break;
      }
    }
    if (!assignment) {
      const rows = probe.node
        ? registry.targets
        : registry.targets.filter((t) => t.probe_id === probe.id);
      const nodes = probe.node
        ? [probe.node]
        : registry.probes.filter((p) => p.node).map((p) => p.node);
      const direction = probe.node ? m.directions[0] : m.directions[1];
      const choices = [];
      for (const node of nodes)
        for (const target of rows)
          for (const family of [4, 6]) {
            const job = pair(node, target, direction, family, "latency", now);
            if (!eligible(job)) continue;
            const key = `${node}/${target.id}/${family}/${direction}`;
            if (!next.has(key)) next.set(key, now + crypto.randomInt(10000));
            if (next.get(key) <= now) choices.push([key, job]);
          }
      if (choices.length) {
        const [key, job] = choices[cursor++ % choices.length];
        next.set(key, now + m.interval + crypto.randomInt(30000));
        assignment = job;
      }
    }
    if (!assignment) return null;
    const id = Math.max(serial + 1, now * 100);
    data.write("serial.json", id);
    serial = id;
    const job = {
      ...assignment,
      id,
      nonce: crypto.randomBytes(16).toString("hex"),
      issued_at: now,
      deadline: now + leaseMs,
      port: 0,
    };
    const role = job.kind === "route" ? "measure" : "listen";
    jobs.set(id, {
      job,
      state: role === "measure" ? "measuring" : "listening",
    });
    return { ...job, role };
  }

  function handle(attestation) {
    const now = clock();
    expire(now);
    const probe = registry.probes.find((p) => p.id === attestation.probe_id);
    if (!probe || probe.paused || probe.cert_sha256 !== attestation.cert_sha256)
      return { error: "unauthorized probe" };
    const message = attestation.message;
    if (!message || message.version !== 1) return { error: "invalid version" };
    if (message.type === "poll") {
      const addresses = message.addresses;
      if (
        !Array.isArray(addresses) ||
        addresses.length < 1 ||
        addresses.length > 2 ||
        new Set(addresses).size !== addresses.length ||
        !addresses.every(
          (ip) =>
            typeof ip === "string" && (ip === probe.ipv4 || ip === probe.ipv6),
        ) ||
        typeof message.benchmark !== "boolean"
      )
        return { error: "invalid capability heartbeat" };
      seen.set(probe.id, {
        at: now,
        families: addresses.map((ip) => (ip === probe.ipv4 ? 4 : 6)),
        benchmark: message.benchmark,
      });
      for (const state of jobs.values()) {
        const { job } = state;
        if (state.state === "ready" && job.source.probe_id === probe.id) {
          if (
            !active(
              registry.probes.find((p) => p.id === job.destination.probe_id),
              job.address_family,
              now,
            )
          )
            break;
          state.state = "measuring";
          return { version: 1, job: { ...job, role: "measure" } };
        }
      }
      return { version: 1, job: schedule(probe, now) };
    }
    const state = jobs.get(message.id);
    if (!state || state.job.nonce !== message.nonce)
      return { error: "no active lease" };
    const { job } = state;
    if (
      message.type === "ready" &&
      state.state === "listening" &&
      job.destination.probe_id === probe.id
    ) {
      if (message.port === 0) {
        jobs.delete(job.id);
        return { version: 1 };
      }
      if (!m.integer(message.port, m.portMin, m.portMax))
        return { error: "invalid listener port" };
      job.port = message.port;
      state.state = "ready";
      return { version: 1 };
    }
    if (
      message.type === "result" &&
      state.state === "measuring" &&
      job.source.probe_id === probe.id
    ) {
      if (!attestation.signature) return { error: "missing probe signature" };
      let result;
      try {
        result = m.result(message.result, job, now);
      } catch (error) {
        return { error: error.message };
      }
      jobs.delete(job.id);
      data.record(job, result, attestation.signature);
      return { version: 1 };
    }
    return { error: "wrong lease recipient or phase" };
  }

  function manual(request, kind) {
    const now = clock();
    expire(now);
    const target = registry.targets.find((t) => t.id === request.target_id);
    if (
      !target ||
      !m.uuid(request.node) ||
      !m.directions.includes(request.direction) ||
      ![4, 6].includes(request.family) ||
      !pair(request.node, target, request.direction, request.family, kind, now)
    )
      return false;
    const key = `${kind}/${request.node}`;
    if (manualRequests.size >= 4 || (next.get(key) || 0) > now) return false;
    next.set(key, now + m.interval);
    manualRequests.set(key, {
      kind,
      node: request.node,
      target_id: target.id,
      direction: request.direction,
      family: request.family,
      deadline: now + leaseMs,
    });
    return true;
  }

  return {
    replace,
    handle,
    benchmark: (request) => manual(request, "benchmark"),
    route: (request) => manual(request, "route"),
    health: (probe, family, now) => active(probe, family, now),
  };
}

module.exports = { scheduler };
