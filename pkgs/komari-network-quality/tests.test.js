"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const test = require("node:test");
const assets = process.env.KOMARI_NQ_ASSETS
  ? path.resolve(process.env.KOMARI_NQ_ASSETS)
  : fs.existsSync(path.join(__dirname, "assets"))
    ? path.join(__dirname, "assets")
    : path.join(__dirname, "../assets");
const model = require(path.join(assets, "model.js"));
const { scheduler } = require(path.join(assets, "queue.js"));
const { store } = require(path.join(assets, "store.js"));

test("the first target registry is nine disabled mainland carrier entries", () => {
  assert.equal(model.initial.version, 1);
  assert.equal(model.initial.targets.length, 9);
  assert.ok(
    model.initial.targets.every(
      (target) => !target.enabled && target.probe_id === null,
    ),
  );
  assert.deepEqual(
    new Set(model.initial.targets.map((target) => target.carrier)),
    new Set(model.carriers || ["telecom", "unicom", "mobile"]),
  );
});

test("a non-carrier test probe stays explicitly labeled as test", () => {
  const targets = model.registry({
    ...model.initial,
    targets: [
      ...model.initial.targets,
      {
        id: "sjc2-test",
        province: "United States",
        city: "San Jose",
        carrier: "test",
        probe_id: null,
        enabled: false,
      },
    ],
  });
  assert.equal(targets.targets.at(-1).carrier, "test");
  assert.equal(targets.targets.at(-1).id, "sjc2-test");
});

test("TCP connect statistics keep timeout separate from packet loss", () => {
  const stats = model.statistics([
    [
      ["received", 1000],
      ["timeout", null],
      ["connection_error", null],
      ["received", 3000],
    ],
  ]);
  assert.equal(stats.sent, 4);
  assert.equal(stats.received, 2);
  assert.equal(stats.timeouts, 1);
  assert.equal(stats.connection_errors, 1);
  assert.equal(stats.loss_percent, null);
  assert.equal(stats.connection_failure_percent, 50);
  assert.equal(stats.p50_ms, 2);
});

test("route result contract accepts public policy table and preserves hop timeouts", () => {
  const job = {
    version: 1,
    id: 42,
    nonce: "0123456789abcdef0123456789abcdef",
    issued_at: 100000,
    deadline: 150000,
    address_family: 4,
    kind: "route",
    sample_count: 0,
    source: { ip: "8.8.8.8" },
    destination: { ip: "1.1.1.1" },
  };
  const path = {
    source_public_ip: "8.8.8.8",
    destination_public_ip: "1.1.1.1",
    source_interface: "eth0",
    route_table: 100,
    address_family: 4,
    path_validation: "public",
  };
  const result = model.result(
    {
      version: 1,
      id: 42,
      nonce: job.nonce,
      measured_at: 101000,
      duration_ms: 1000,
      status: "measured",
      samples: [],
      route: {
        tool: "traceroute",
        target: "1.1.1.1",
        address_family: 4,
        completed: false,
        hops: [
          {
            index: 1,
            address: "192.0.2.1",
            rtt_us: [1000],
            timeouts: 2,
            response_rate: 1 / 3,
          },
        ],
        raw: "1 192.0.2.1 1ms * *",
        path,
      },
    },
    job,
    101000,
  );
  assert.equal(result.route.path.route_table, 100);
  assert.equal(result.route.hops[0].timeouts, 2);
  assert.throws(() =>
    model.result(
      {
        ...result,
        route: {
          ...result.route,
          path: { ...path, path_validation: "overlay" },
        },
      },
      job,
      101000,
    ),
  );
});

test("admin route snapshots are delivered only to the selected source probe", () => {
  let now = 200000;
  const nodeUUID = "11111111-1111-4111-8111-111111111111";
  const registry = {
    version: 1,
    probes: [
      {
        id: "node-probe",
        node: nodeUUID,
        node_name: "Tokyo",
        ipv4: "8.8.8.8",
        ipv6: null,
        cert_sha256: "a".repeat(64),
        job_key_sha256: "c".repeat(64),
        paused: false,
      },
      {
        id: "carrier-probe",
        node: null,
        node_name: null,
        ipv4: "1.1.1.1",
        ipv6: null,
        cert_sha256: "b".repeat(64),
        job_key_sha256: "d".repeat(64),
        paused: false,
      },
    ],
    targets: model.initial.targets.map((target) =>
      target.id === "beijing-ct"
        ? { ...target, probe_id: "carrier-probe", enabled: true }
        : target,
    ),
  };
  const data = { read: (_name, fallback) => fallback, write() {}, record() {} };
  const queue = scheduler(data, model.registry(registry), () => now);
  const heartbeat = (probe, ip) =>
    queue.handle({
      probe_id: probe.id,
      cert_sha256: probe.cert_sha256,
      message: { version: 1, type: "poll", addresses: [ip], benchmark: true },
    });
  heartbeat(registry.probes[0], "8.8.8.8");
  heartbeat(registry.probes[1], "1.1.1.1");
  assert.equal(
    queue.route({
      node: nodeUUID,
      target_id: "beijing-ct",
      direction: "node_to_mainland",
      family: 4,
    }),
    true,
  );
  now += 1;
  const result = heartbeat(registry.probes[0], "8.8.8.8");
  assert.equal(result.job.kind, "route");
  assert.equal(result.job.role, "measure");
  assert.equal(result.job.source.probe_id, "node-probe");
  assert.equal(result.job.destination.probe_id, "carrier-probe");
});

test("benchmark storage keeps failed and legacy runs without presenting false throughput", () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "komari-nq-store-"));
  try {
    const data = store(root);
    const job = {
      node: "11111111-1111-4111-8111-111111111111",
      target_id: "sjc2-test",
      address_family: 4,
      direction: "node_to_mainland",
      protocol: "tcp",
      source: { probe_id: "node-probe" },
      destination: { probe_id: "test-probe" },
    };
    const measuredAt = Date.now();
    data.record(
      { ...job, id: 1, kind: "benchmark" },
      {
        status: "measured",
        measured_at: measuredAt,
        duration_ms: 1000,
        benchmark: {
          timing: "ack-v1",
          bytes: 4194304,
          upload_us: 200000,
          download_us: 400000,
          rtt_us: 100000,
          path: { path_validation: "public" },
        },
      },
      "signature",
    );
    data.record(
      { ...job, id: 2, kind: "benchmark" },
      {
        status: "unavailable",
        measured_at: measuredAt + 1,
        duration_ms: 1000,
        benchmark: null,
      },
      "signature",
    );

    const day = new Date(measuredAt).toISOString().slice(0, 10);
    const file = path.join(
      root,
      "benchmarks",
      day,
      `${job.node}/${job.target_id}/${job.address_family}/${job.direction}.jsonl`,
    );
    fs.appendFileSync(
      file,
      `${JSON.stringify({
        id: 3,
        measured_at: measuredAt + 2,
        status: "measured",
        bytes: 4194304,
        upload_mbps: 33554.432,
        download_mbps: 20,
        source_probe: "node-probe",
        destination_probe: "test-probe",
      })}\n`,
    );

    const rows = data.history(
      "benchmarks",
      `${job.node}/${job.target_id}/4/${job.direction}`,
      measuredAt - 1,
      measuredAt + 10,
    );
    assert.equal(rows.length, 3);
    assert.equal(rows.find((row) => row.id === 1).timing, "ack-v1");
    assert.equal(rows.find((row) => row.id === 1).upload_mbps, 167.77216);
    assert.equal(rows.find((row) => row.id === 2).status, "unavailable");
    assert.equal(rows.find((row) => row.id === 2).upload_mbps, null);
    assert.equal(rows.find((row) => row.id === 3).status, "inconclusive");
    assert.equal(rows.find((row) => row.id === 3).reason, "legacy_timing");
    assert.equal(rows.find((row) => row.id === 3).upload_mbps, null);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});
