"use strict";

const fs = require("fs");
const path = require("path");
const { statistics, windows } = require("./model.js");
const day = 86400000;
const maxDayBytes = 1024 * 1024;
const date = (time) => new Date(time).toISOString().slice(0, 10);

function store(root) {
  function write(name, value) {
    const file = path.join(root, name);
    fs.writeFileSync(file + ".tmp", JSON.stringify(value), { mode: 0o600 });
    fs.renameSync(file + ".tmp", file);
  }

  function read(name, fallback) {
    const file = path.join(root, name);
    if (!fs.existsSync(file)) return fallback;
    try {
      if (fs.statSync(file).size > maxDayBytes)
        throw Error("oversized data file");
      return JSON.parse(fs.readFileSync(file, "utf8"));
    } catch (error) {
      throw error;
    }
  }

  function appendAt(name, value) {
    const file = path.join(root, name);
    fs.mkdirSync(path.dirname(file), { recursive: true, mode: 0o700 });
    const line = JSON.stringify(value) + "\n";
    if (
      fs.existsSync(file) &&
      fs.statSync(file).size + line.length * 4 > maxDayBytes
    )
      throw Error("daily storage quota exceeded");
    fs.appendFileSync(file, line, { mode: 0o600 });
  }

  function rowsAt(name) {
    const file = path.join(root, name);
    if (!fs.existsSync(file)) return [];
    if (fs.statSync(file).size > maxDayBytes)
      throw Error("daily storage quota exceeded");
    const lines = fs.readFileSync(file, "utf8").split("\n");
    // A crash may interrupt the last append. Discard an incomplete tail, not a complete row.
    lines.pop();
    return lines.map((line) => JSON.parse(line));
  }

  const latest = new Map();
  function record(job, result, signature) {
    const key = `${job.node}/${job.target_id}/${job.address_family}/${job.direction}`;
    const name = `${date(result.measured_at)}/${key}.jsonl`;
    const report = {
      id: job.id,
      measured_at: result.measured_at,
      source_probe: job.source.probe_id,
      destination_probe: job.destination.probe_id,
      protocol: job.protocol,
      status: result.status,
    };
    appendAt(`raw/${name}`, { job, result, signature });
    if (job.kind === "route") {
      appendAt(`routes/${name}`, { ...report, route: result.route || null });
      return;
    }
    if (job.kind === "benchmark") {
      const b = result.benchmark;
      appendAt(`benchmarks/${name}`, {
        ...report,
        bytes: b ? b.bytes : null,
        timing: b ? b.timing : null,
        duration_ms: result.duration_ms,
        path: b ? b.path : null,
        upload_us: b ? b.upload_us : null,
        download_us: b ? b.download_us : null,
        upload_mbps: b ? (b.bytes * 8) / b.upload_us : null,
        download_mbps: b ? (b.bytes * 8) / b.download_us : null,
        rtt_ms: b ? b.rtt_us / 1000 : null,
        jitter_ms: null,
        retransmissions: null,
      });
      return;
    }
    const batch = result.samples.map((s) => [s.outcome, s.rtt_us]);
    appendAt(`latency/${name}`, { ...report, batch });
    latest.set(key, { ...report, batch });
  }

  function history(kind, key, since, now) {
    const rows = [];
    for (
      let time = Math.floor(now / day) * day;
      time + day > since;
      time -= day
    ) {
      for (const row of rowsAt(`${kind}/${date(time)}/${key}.jsonl`)) {
        if (row.measured_at < since || row.measured_at > now + 5000) continue;
        if (
          kind === "benchmarks" &&
          row.status === "measured" &&
          row.timing !== "ack-v1"
        ) {
          rows.push({
            ...row,
            status: "inconclusive",
            reason: "legacy_timing",
            upload_mbps: null,
            download_mbps: null,
          });
        } else rows.push(row);
      }
    }
    return rows.sort((a, b) => a.measured_at - b.measured_at || a.id - b.id);
  }

  function summary(key, now) {
    if (!latest.has(key))
      latest.set(key, history("latency", key, now - day, now).pop() || null);
    const row = latest.get(key);
    if (!row || row.measured_at < now - day) return null;
    return {
      ...row,
      batch: undefined,
      stats: row.batch.length ? statistics([row.batch]) : null,
    };
  }

  function series(key, range, now) {
    const [hours, seconds] = windows[range];
    const groups = new Map();
    for (const row of history("latency", key, now - hours * 3600000, now)) {
      const time = seconds
        ? Math.floor(row.measured_at / (seconds * 1000)) * seconds * 1000
        : row.measured_at;
      if (!groups.has(time)) groups.set(time, []);
      groups.get(time).push(row);
    }
    return Array.from(groups, ([measured_at, group]) => {
      const batches = group
        .map((row) => row.batch)
        .filter((batch) => batch.length);
      return {
        measured_at,
        stats: batches.length ? statistics(batches) : null,
      };
    });
  }

  function prune(now) {
    for (const [kind, days] of [
      ["raw", 2],
      ["latency", 30],
      ["routes", 30],
      ["benchmarks", 30],
    ]) {
      const dir = path.join(root, kind);
      if (!fs.existsSync(dir)) continue;
      for (const name of fs.readdirSync(dir)) {
        if (/^\d{4}-\d{2}-\d{2}$/.test(name) && name < date(now - days * day)) {
          fs.rmSync(path.join(dir, name), { recursive: true, force: true });
        }
      }
    }
    for (const [key, row] of latest)
      if (!row || row.measured_at < now - day) latest.delete(key);
  }

  function purge() {
    for (const name of ["raw", "latency", "routes", "benchmarks"])
      fs.rmSync(path.join(root, name), { recursive: true, force: true });
    latest.clear();
  }

  return { read, write, record, history, summary, series, prune, purge };
}

module.exports = { store };
