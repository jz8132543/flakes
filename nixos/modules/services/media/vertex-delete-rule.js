(maindata, torrent) => {
  const GiB = 1024 * 1024 * 1024;
  const KiB = 1024;
  const now = moment().unix();
  const data = maindata || {};
  const item = torrent || {};

  const category = String(item.category || "");
  const tags = String(item.tags || "");
  const isKeep = /(^|[,\s;])keep([,\s;]|$)/i.test(`${category} ${tags}`);
  if (isKeep) return false;

  const addedAt = Number(item.addedTime || 0);
  const completedAt = Number(item.completedTime || 0);
  const addedAge = addedAt > 0 ? Math.max(0, now - addedAt) : 0;
  const completedAge =
    completedAt > 0 ? Math.max(0, now - completedAt) : addedAge;

  const progress = Number(item.progress || 0);
  const completed = progress >= 1;
  const uploadSpeedValue = Number(item.uploadSpeed);
  const uploadSpeed =
    Number.isFinite(uploadSpeedValue) && uploadSpeedValue >= 0
      ? uploadSpeedValue
      : Infinity;
  const leechersValue = Number(item.leecher);
  const hasLeecherCount = Number.isFinite(leechersValue) && leechersValue >= 0;
  const leechers = hasLeecherCount ? leechersValue : Infinity;
  const seeders = Number(item.seeder || 0);
  const ratio = Number(item.ratio || 0);
  const origin = item.originProp || {};
  const lastActivityAt = Number(origin.last_activity || 0);
  const lastActivityAge =
    lastActivityAt > 0 ? Math.max(0, now - lastActivityAt) : addedAge;
  const freeSpaceValue = data.freeSpaceOnDisk;
  const freeSpace =
    Number.isFinite(freeSpaceValue) && freeSpaceValue >= 0
      ? freeSpaceValue
      : Infinity;

  if (freeSpace < 30 * GiB) {
    // Keep the selection stable long enough for Vertex's 60-second fitTime.
    // The rule's deleteNum limits this destructive last resort to one torrent
    // per auto-delete run.
    const candidateHashes = (Array.isArray(data.torrents) ? data.torrents : [])
      .filter((candidate) => {
        const candidateCategory = String(candidate.category || "");
        const candidateTags = String(candidate.tags || "");
        return (
          (candidateCategory === "PT" || candidateCategory.startsWith("PT/")) &&
          !/(^|[,\s;])keep([,\s;]|$)/i.test(
            `${candidateCategory} ${candidateTags}`,
          )
        );
      })
      .map((candidate) => String(candidate.hash || ""))
      .filter(Boolean)
      .sort();
    if (candidateHashes.length === 0) return false;

    const seed = `${Math.floor(now / (60 * 60))}:${candidateHashes.join(",")}`;
    let randomValue = 2166136261;
    for (let index = 0; index < seed.length; index += 1) {
      randomValue = Math.imul(randomValue ^ seed.charCodeAt(index), 16777619);
    }
    const selectedHash =
      candidateHashes[(randomValue >>> 0) % candidateHashes.length];
    return String(item.hash || "") === selectedHash;
  }

  // The under-30-GiB last resort must not deadlock on a newly added torrent.
  // At higher free space, give new torrents time to enter the swarm.
  if (addedAge < 30 * 60) return false;

  // Normal operation never deletes a torrent. Download speed is deliberately
  // not considered; this policy is based on disk pressure and upload activity.
  if (freeSpace >= 80 * GiB) return false;

  if (freeSpace < 50 * GiB) {
    // At the critical threshold, reclaim one old, inactive PT seed at a time.
    // RSS space limits only reject new items, so this is the existing-torrent
    // fallback. Keep other categories, active demand, and unknown activity.
    if (category !== "PT" && !category.startsWith("PT/")) return false;
    if (completed) {
      if (
        completedAt <= 0 ||
        !hasLeecherCount ||
        completedAge < 24 * 60 * 60 ||
        lastActivityAt <= 0 ||
        lastActivityAge < 24 * 60 * 60 ||
        leechers > 0 ||
        uploadSpeed > 64 * KiB
      )
        return false;
      return true;
    }

    // Keep the existing last-resort rule for downloads that never obtained
    // data or availability; do not discard partially downloaded content.
    const availability = Number(origin.availability || item.availability || 0);
    const downloaded = Number(item.downloaded || 0);
    return (
      addedAge >= 2 * 60 * 60 &&
      progress < 0.05 &&
      availability <= 0 &&
      downloaded === 0 &&
      leechers === 0
    );
  }

  // Under disk pressure, reclaim only genuinely cold torrents first. A task
  // with any current upload or recent activity remains protected.
  if (uploadSpeed > 0 || lastActivityAge < 6 * 60 * 60) return false;

  if (completed) {
    if (completedAge < 2 * 60 * 60) return false;
    // Keep rare swarms unless they have already reached a strong ratio. This
    // protects torrents with long-term seeding value even when a tracker
    // snapshot temporarily reports no leechers.
    if (seeders <= 25 && (leechers > 0 || ratio < 2)) return false;
    return true;
  }

  // A stalled zero-progress download is the last-resort emergency candidate.
  // It must have no availability, no downloaded bytes, and no tracker leechers.
  const availability = Number(origin.availability || item.availability || 0);
  const downloaded = Number(item.downloaded || 0);
  return (
    addedAge >= 2 * 60 * 60 &&
    progress < 0.05 &&
    availability <= 0 &&
    downloaded === 0 &&
    leechers === 0
  );
};
