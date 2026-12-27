"use strict";

const server = require("server");
const fs = require("fs");
const path = require("path");
const crypto = require("crypto");
const m = require("./model.js");
const { store } = require("./store.js");
const { scheduler } = require("./queue.js");
const prefix = "/komari-network-quality/v1";
const adminPrefix = "/api/komari-network-quality/v1";
const controlPath = "/komari-network-quality/v1/control";

function respond(res, status, value, proof) {
  const body = JSON.stringify(value);
  res.statusCode = status;
  res.setHeader("Content-Type", "application/json; charset=utf-8");
  res.setHeader("Cache-Control", "no-store");
  if (proof) res.setHeader("X-Komari-NQ-Proof", proof(body));
  res.end(body);
}

function load() {
  const data = store(__storageDir__);
  let registry = m.registry(data.read("registry.json", m.initial));
  const queue = scheduler(data, registry);
  const keyPath = path.join(__storageDir__, "control.key");
  const rawKey = fs.existsSync(keyPath)
    ? fs.readFileSync(keyPath, "utf8").trim()
    : null;
  if (rawKey !== null && !m.sha256(rawKey))
    throw Error("control.key must be a 256-bit hex key");
  const key = rawKey === null ? null : Buffer.from(rawKey, "hex");
  const authenticatedRequests = new Map();
  const features = {
    routes: true,
    profiles: false,
    benchmarks: key !== null,
    bgp: false,
  };

  // The native router reserves /api/plugin/<short>/* for manifest pages.
  // Only the loopback gateway has the MAC key; forwarded TLS headers are not credentials.
  server.route("POST", controlPath, (req, res) => {
    const mac = (text) =>
      crypto.createHmac("sha256", key).update(text).digest("hex");
    const requestProof = req.headers["x-komari-nq-proof"];
    if (
      !key ||
      !m.sha256(requestProof) ||
      !crypto.timingSafeEqual(
        Buffer.from(requestProof, "hex"),
        Buffer.from(mac("request-v1\n" + req.body), "hex"),
      )
    ) {
      respond(res, 403, { error: "control authentication required" });
      return;
    }
    const now = Date.now();
    let body, message;
    try {
      body = JSON.parse(req.body);
      if (
        body.version !== 1 ||
        !m.id(body.probe_id) ||
        !m.sha256(body.cert_sha256) ||
        !m.integer(body.issued_at, now - 15000, now + 5000) ||
        typeof body.nonce !== "string" ||
        !/^[0-9a-f]{32}$/.test(body.nonce) ||
        typeof body.payload !== "string" ||
        body.payload.length > 32768 ||
        typeof body.signature !== "string" ||
        !/^[A-Za-z0-9+/]{86}==$/.test(body.signature) ||
        Buffer.from(body.signature, "base64").length !== 64 ||
        typeof body.public_key !== "string" ||
        body.public_key.length > 160 ||
        !crypto.verify(
          null,
          body.payload,
          body.public_key,
          Buffer.from(body.signature, "base64"),
        )
      ) {
        throw Error("invalid attestation");
      }
      const probe = registry.probes.find((item) => item.id === body.probe_id);
      if (
        !probe ||
        probe.cert_sha256 !== body.cert_sha256 ||
        crypto.createHash("sha256").update(body.public_key).digest("hex") !==
          probe.job_key_sha256
      )
        throw Error("unregistered probe key");
      message = JSON.parse(body.payload);
    } catch (_) {
      respond(res, 403, { error: "invalid probe attestation" });
      return;
    }
    for (const [nonce, until] of authenticatedRequests)
      if (until < now) authenticatedRequests.delete(nonce);
    if (
      authenticatedRequests.size >= 4096 ||
      authenticatedRequests.has(body.nonce)
    ) {
      respond(res, 409, { error: "duplicate or overloaded control request" });
      return;
    }
    authenticatedRequests.set(body.nonce, body.issued_at + 15000);
    let reply;
    try {
      reply = queue.handle({
        probe_id: body.probe_id,
        cert_sha256: body.cert_sha256,
        message,
        signature: {
          public_key: body.public_key,
          payload: body.payload,
          signature: body.signature,
          cert_sha256: body.cert_sha256,
        },
      });
    } catch (_) {
      console.error("Control storage operation failed");
      reply = { error: "control storage unavailable" };
    }
    if (reply.error)
      console.warn(
        "Rejected probe control request",
        body.probe_id,
        reply.error,
      );
    respond(res, 200, reply, (responseBody) =>
      mac("response-v1\n" + body.nonce + "\n" + responseBody),
    );
  });

  const admin = (method, action, handle) =>
    server.route(method, `${adminPrefix}/admin/${action}`, (req, res) => {
      const principal = req.context && req.context.principal;
      if (
        !principal ||
        principal.type !== "user" ||
        !Array.isArray(principal.roles) ||
        !principal.roles.includes("admin")
      ) {
        respond(res, 403, { error: "Komari administrator session required" });
        return;
      }
      if (
        method !== "GET" &&
        (req.headers["sec-fetch-site"] !== "same-origin" ||
          typeof req.headers["content-type"] !== "string" ||
          !req.headers["content-type"].startsWith("application/json"))
      ) {
        respond(res, 403, { error: "same-origin JSON request required" });
        return;
      }
      let body = null;
      try {
        if (method !== "GET") body = JSON.parse(req.body);
      } catch (_) {
        respond(res, 400, { error: "invalid JSON" });
        return;
      }
      try {
        const reply = handle(body, principal.user_uuid);
        respond(res, reply.error ? 400 : 200, reply);
      } catch (_) {
        console.error("Admin storage operation failed", action);
        respond(res, 503, { error: "storage unavailable" });
      }
    });
  const audit = (action, user) =>
    console.info("Network quality administrator action", action, user);
  admin("GET", "registry", () => ({
    ...registry,
    control_ready: key !== null,
    health: registry.probes.map((p) => ({
      id: p.id,
      ipv4: queue.health(p, 4, Date.now()),
      ipv6: queue.health(p, 6, Date.now()),
    })),
  }));
  admin("PUT", "registry", (value, user) => {
    let replacement;
    try {
      replacement = m.registry(value, registry);
    } catch (error) {
      return { error: error.message };
    }
    data.write("registry.json", replacement);
    queue.replace(replacement);
    registry = replacement;
    audit("registry replaced", user);
    return { version: 1 };
  });
  admin("POST", "benchmark", (value, user) => {
    if (!key || !value || !queue.benchmark(value))
      return {
        error:
          "both probes must be online with benchmarks enabled; check the quota",
      };
    audit("benchmark queued", user);
    return { version: 1 };
  });
  admin("POST", "route", (value, user) => {
    if (!key || !value || !queue.route(value))
      return {
        error:
          "control authentication is not ready, or both probes are not online",
      };
    audit("route snapshot queued", user);
    return { version: 1 };
  });
  admin("POST", "purge", (value, user) => {
    if (!value || value.confirm !== "purge-measurements")
      return { error: "confirmation required" };
    queue.replace(registry);
    data.purge();
    audit("measurement data purged", user);
    return { version: 1 };
  });

  const read = (action, handle) =>
    server.route("GET", `${prefix}/public/${action}`, async (req, res) => {
      const query = req.query || {};
      const range = query.range || "1h";
      const family = query.ip_version || "4";
      if (
        !Object.prototype.hasOwnProperty.call(m.windows, range) ||
        !["4", "6"].includes(family) ||
        (query.node && !m.uuid(query.node)) ||
        (query.target && !m.id(query.target))
      ) {
        respond(res, 400, { error: "invalid query" });
        return;
      }
      try {
        const nodes = registry.probes
          .filter((p) => p.node && !p.paused)
          .map((p) => ({ id: p.node, name: p.node_name || p.node }));
        const node = query.node || (nodes[0] && nodes[0].id) || null;
        if (node && !nodes.some((n) => n.id === node)) {
          respond(res, 404, { error: "node not found" });
          return;
        }
        const target = registry.targets.find((t) => t.id === query.target);
        if (query.target && !target) {
          respond(res, 404, { error: "target not found" });
          return;
        }
        const value = handle({
          nodes,
          node,
          target,
          range,
          family,
          now: Date.now(),
        });
        respond(res, 200, { version: 1, ...value });
      } catch (_) {
        respond(res, 503, { error: "network quality temporarily unavailable" });
      }
    });

  read("summary", ({ nodes, node, family, now }) => ({
    nodes,
    node,
    features,
    targets: registry.targets.map((t) => {
      const directions = {};
      const mainland = registry.probes.find((p) => p.id === t.probe_id);
      const overseas = registry.probes.find((p) => p.node === node && node);
      for (const direction of m.directions) {
        const row =
          node && t.enabled
            ? data.summary(`${node}/${t.id}/${family}/${direction}`, now)
            : null;
        const online =
          mainland &&
          overseas &&
          [mainland, overseas].every((p) =>
            queue.health(p, Number(family), now),
          );
        let state = "missing";
        if (row && (!online || row.measured_at < now - 2 * m.interval))
          state = "stale";
        else if (
          row &&
          (!row.stats ||
            (!row.stats.received &&
              (row.stats.protocol_errors || row.stats.invalid_responses)))
        )
          state = "inconclusive";
        else if (row) state = "measured";
        directions[direction] = row
          ? { ...row, state }
          : {
              state,
              measured_at: null,
              source_probe: null,
              destination_probe: null,
              protocol: null,
              stats: null,
            };
      }
      return {
        id: t.id,
        province: t.province,
        city: t.city,
        carrier: t.carrier,
        enabled: t.enabled,
        directions,
      };
    }),
  }));
  read("latency", ({ node, target, family, range, now }) => ({
    resolution_seconds: m.windows[range][1],
    series:
      node && target
        ? m.directions.flatMap((direction) =>
            data
              .series(`${node}/${target.id}/${family}/${direction}`, range, now)
              .map((row) => ({ ...row, direction })),
          )
        : [],
  }));
  read("benchmarks", ({ node, target, family, range, now }) => ({
    runs:
      node && target
        ? m.directions
            .flatMap((direction) =>
              data
                .history(
                  "benchmarks",
                  `${node}/${target.id}/${family}/${direction}`,
                  now - m.windows[range][0] * 3600000,
                  now,
                )
                .map((row) => ({ ...row, direction })),
            )
            .sort((a, b) => b.measured_at - a.measured_at)
            .slice(0, 50)
        : [],
  }));
  read("routes", ({ node, target, family, range, now }) => {
    const snapshots =
      node && target
        ? m.directions
            .flatMap((direction) =>
              data
                .history(
                  "routes",
                  `${node}/${target.id}/${family}/${direction}`,
                  now - m.windows[range][0] * 3600000,
                  now,
                )
                .map((row) => ({ ...row, direction })),
            )
            .sort((a, b) => b.measured_at - a.measured_at)
            .slice(0, 20)
        : [];
    const latest = snapshots[0];
    const state = !latest
      ? "missing"
      : latest.status !== "measured" || !latest.route || !latest.route.completed
        ? "inconclusive"
        : latest.measured_at < now - 86400000
          ? "stale"
          : "measured";
    return { supported: true, state, snapshots };
  });
  read("probe-status", ({ family, now }) => ({
    targets: registry.targets.map((t) => {
      const probe = registry.probes.find((p) => p.id === t.probe_id);
      return {
        id: t.id,
        state:
          !t.enabled || !probe
            ? "missing"
            : queue.health(probe, Number(family), now)
              ? "online"
              : "offline",
      };
    }),
  }));
  for (const action of ["profiles", "bgp"])
    read(action, () => ({ supported: false, state: "missing" }));
  server.static("/network-quality", "public", { spa: true });
  server.cron("@every 6h", () => data.prune(Date.now()));
}
