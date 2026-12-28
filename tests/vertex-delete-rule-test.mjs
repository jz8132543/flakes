import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import process from "node:process";
import vm from "node:vm";

const source = readFileSync(process.argv[2], "utf8");
const now = 2_000_000_000;
const rule = vm.runInNewContext(`(${source.trim().replace(/;$/, "")})`, {
  moment: () => ({ unix: () => now }),
});

const GiB = 1024 ** 3;
const hours = (value) => value * 60 * 60;
const torrent = (overrides = {}) => ({
  addedTime: now - hours(24),
  completedTime: now - hours(12),
  progress: 1,
  uploadSpeed: 0,
  downloadSpeed: 99 * 1024 * 1024,
  leecher: 0,
  seeder: 100,
  ratio: 1,
  downloaded: 1024,
  originProp: { last_activity: now - hours(12), availability: 1 },
  ...overrides,
});
const criticalCandidate = (overrides = {}) =>
  torrent({
    category: "PT",
    addedTime: now - hours(48),
    completedTime: now - hours(48),
    uploadSpeed: 0,
    leecher: 0,
    seeder: 1,
    ratio: 0.1,
    originProp: { last_activity: now - hours(48), availability: 1 },
    ...overrides,
  });

const assertKeeps = (message, maindata, item) =>
  assert.equal(rule(maindata, item), false, message);
const assertDeletes = (message, maindata, item) =>
  assert.equal(rule(maindata, item), true, message);

assertKeeps(
  "normal disk usage must not delete cold torrents",
  { freeSpaceOnDisk: 100 * GiB },
  torrent(),
);
assertKeeps(
  "keep category must always be protected",
  { freeSpaceOnDisk: 1 * GiB },
  torrent({ category: "keep" }),
);
assertKeeps(
  "keep tag must always be protected",
  { freeSpaceOnDisk: 1 * GiB },
  torrent({ tags: "foo,keep,bar" }),
);
assertKeeps(
  "current upload must be protected even under disk pressure",
  { freeSpaceOnDisk: 79 * GiB },
  torrent({ uploadSpeed: 1 }),
);
assertKeeps(
  "recent activity must be protected under disk pressure",
  { freeSpaceOnDisk: 79 * GiB },
  torrent({ originProp: { last_activity: now - hours(5), availability: 1 } }),
);
assertKeeps(
  "rare low-ratio swarms must be protected",
  { freeSpaceOnDisk: 79 * GiB },
  torrent({ seeder: 10 }),
);
assertKeeps(
  "new torrents must be protected",
  { freeSpaceOnDisk: 79 * GiB },
  torrent({ addedTime: now - 10 * 60, completedTime: now - 10 * 60 }),
);

assertDeletes(
  "cold oversaturated completed torrents are emergency candidates",
  { freeSpaceOnDisk: 79 * GiB },
  torrent(),
);
assertDeletes(
  "ratio-complete cold torrents can be reclaimed",
  { freeSpaceOnDisk: 79 * GiB },
  torrent({ seeder: 10, ratio: 2 }),
);
assertDeletes(
  "zero-availability zero-progress downloads are last-resort candidates",
  { freeSpaceOnDisk: 79 * GiB },
  torrent({
    progress: 0,
    completedTime: 0,
    downloaded: 0,
    seeder: 0,
    originProp: { last_activity: now - hours(12), availability: 0 },
  }),
);
assertKeeps(
  "partially downloaded torrents with bytes must be retained",
  { freeSpaceOnDisk: 79 * GiB },
  torrent({
    progress: 0.01,
    completedTime: 0,
    downloaded: 1,
    seeder: 0,
    originProp: { last_activity: now - hours(12), availability: 0 },
  }),
);
assertKeeps("missing disk telemetry must fail closed", {}, torrent());
assertKeeps(
  "50 GiB is not yet in the critical fallback",
  { freeSpaceOnDisk: 50 * GiB },
  criticalCandidate(),
);
assertDeletes(
  "critical fallback reclaims old inactive PT seeds with zero upload",
  { freeSpaceOnDisk: 49 * GiB },
  criticalCandidate(),
);
assertDeletes(
  "critical fallback also reclaims very slow inactive PT seeds",
  { freeSpaceOnDisk: 49 * GiB },
  criticalCandidate({ uploadSpeed: 63 * 1024 }),
);
assertKeeps(
  "critical fallback protects seeds uploading above 64 KiB/s",
  { freeSpaceOnDisk: 49 * GiB },
  criticalCandidate({ uploadSpeed: 65 * 1024 }),
);
assertKeeps(
  "critical fallback protects a PT seed with current leechers",
  { freeSpaceOnDisk: 49 * GiB },
  criticalCandidate({ leecher: 1 }),
);
assertKeeps(
  "critical fallback protects recent activity",
  { freeSpaceOnDisk: 49 * GiB },
  criticalCandidate({
    originProp: { last_activity: now - hours(23), availability: 1 },
  }),
);
assertKeeps(
  "critical fallback protects seeds with unknown activity time",
  { freeSpaceOnDisk: 49 * GiB },
  criticalCandidate({ originProp: { availability: 1 } }),
);
assertKeeps(
  "critical fallback fails closed when upload telemetry is missing",
  { freeSpaceOnDisk: 49 * GiB },
  criticalCandidate({ uploadSpeed: undefined }),
);
assertKeeps(
  "critical fallback fails closed when leecher telemetry is missing",
  { freeSpaceOnDisk: 49 * GiB },
  criticalCandidate({ leecher: undefined }),
);
assertKeeps(
  "critical fallback protects recently completed seeds",
  { freeSpaceOnDisk: 49 * GiB },
  criticalCandidate({ completedTime: now - hours(23) }),
);
assertKeeps(
  "critical fallback does not delete non-PT content",
  { freeSpaceOnDisk: 49 * GiB },
  criticalCandidate({ category: "radarr" }),
);
assertKeeps(
  "critical fallback still protects keep tags",
  { freeSpaceOnDisk: 49 * GiB },
  criticalCandidate({ tags: "keep" }),
);
assertKeeps(
  "critical fallback does not discard partial downloads with data",
  { freeSpaceOnDisk: 49 * GiB },
  criticalCandidate({ progress: 0.4, completedTime: 0, downloaded: 10 * GiB }),
);

const randomCandidates = [
  criticalCandidate({ hash: "seed-a" }),
  criticalCandidate({ hash: "seed-b", uploadSpeed: 128 * 1024 }),
  criticalCandidate({
    hash: "seed-c",
    progress: 0.4,
    completedTime: 0,
    downloaded: 10 * GiB,
  }),
  criticalCandidate({ hash: "kept-seed", tags: "keep" }),
  criticalCandidate({ hash: "non-pt-seed", category: "radarr" }),
];
const randomDisk = { freeSpaceOnDisk: 29 * GiB, torrents: randomCandidates };
const selectedRandomHashes = randomCandidates
  .filter((item) => rule(randomDisk, item))
  .map((item) => item.hash);
assert.equal(
  selectedRandomHashes.length,
  1,
  "under 30 GiB exactly one PT torrent is selected",
);
assert.ok(["seed-a", "seed-b", "seed-c"].includes(selectedRandomHashes[0]));
assert.deepEqual(
  randomCandidates
    .filter((item) => rule(randomDisk, item))
    .map((item) => item.hash),
  selectedRandomHashes,
  "random fallback selection must remain stable while Vertex's fitTime runs",
);
assert.deepEqual(
  randomCandidates
    .filter((item) => rule({ ...randomDisk, freeSpaceOnDisk: 30 * GiB }, item))
    .map((item) => item.hash),
  ["seed-a"],
  "random fallback must not activate at 30 GiB",
);

const newlyAdded = criticalCandidate({
  hash: "new-pt-torrent",
  addedTime: now - 60,
  completedTime: 0,
  progress: 0.2,
});
assertDeletes(
  "under 30 GiB a new PT torrent cannot block the emergency selection",
  { freeSpaceOnDisk: 29 * GiB, torrents: [newlyAdded] },
  newlyAdded,
);
assertKeeps(
  "new torrent protection still applies above the emergency threshold",
  { freeSpaceOnDisk: 49 * GiB, torrents: [newlyAdded] },
  newlyAdded,
);

for (const freeSpaceOnDisk of [null, undefined, "", NaN, Infinity, -1]) {
  assertKeeps(
    "invalid disk telemetry cannot trigger emergency deletion",
    { freeSpaceOnDisk, torrents: randomCandidates },
    randomCandidates[0],
  );
}

const remainingCandidates = randomCandidates.filter(
  (item) => !selectedRandomHashes.includes(item.hash),
);
assert.equal(
  remainingCandidates.filter((item) =>
    rule({ ...randomDisk, torrents: remainingCandidates }, item),
  ).length,
  1,
  "after refreshing the deleted torrent out, the next cycle selects another candidate",
);
assert.equal(
  randomCandidates.filter((item) =>
    rule({ ...randomDisk, freeSpaceOnDisk: 81 * GiB }, item),
  ).length,
  0,
  "recovery to healthy disk space stops all deletion",
);
