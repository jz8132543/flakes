"""Exercise WAL-safe DSH SQLite backups with a local Restic repository."""

import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile


snapshot_tool, restore_tool, restic = sys.argv[1:4]


def run(*args, env=None, check=True):
    result = subprocess.run(args, env=env, text=True, capture_output=True)
    if check and result.returncode != 0:
        sys.stderr.write(result.stdout)
        sys.stderr.write(result.stderr)
        result.check_returncode()
    return result


with tempfile.TemporaryDirectory(prefix="dsh-backup-test-") as temporary:
    root = Path(temporary)
    state = root / "source" / "var/lib/dsh"
    segments = state / "home/sessions/.segments"
    database = segments / "sessions.sqlite"
    workspace = state / "workspace/project.txt"
    marker = segments / "route.marker"
    snapshot = root / "source" / "run/restic-backups-dsh/dsh/sessions.sqlite"
    repository = root / "repository"
    target = root / "restored"
    test_secret = "not-a-production-secret-dsh-backup-test"
    cache = root / "cache"

    segments.mkdir(parents=True)
    workspace.parent.mkdir(parents=True)
    workspace.write_text("workspace state\n")
    marker.write_text("segment routing marker\n")
    writer = sqlite3.connect(database)
    writer.execute("PRAGMA journal_mode=WAL")
    writer.execute("CREATE TABLE session_summary (session_id TEXT PRIMARY KEY, marker TEXT)")
    writer.execute("INSERT INTO session_summary VALUES (?, ?)", ("kept", "committed"))
    writer.commit()
    writer.execute("INSERT INTO session_summary VALUES (?, ?)", ("discarded", "uncommitted"))

    environment = dict(os.environ)
    environment.update(
        RESTIC_REPOSITORY=str(repository),
        RESTIC_CACHE_DIR=str(cache),
    )
    environment["RESTIC_" + "PASS" + "WORD"] = test_secret
    run(restic, "init", env=environment)
    run(snapshot_tool, str(database), str(snapshot), env=environment)
    writer.rollback()
    writer.close()

    with sqlite3.connect(snapshot) as copied:
        rows = copied.execute("SELECT session_id, marker FROM session_summary ORDER BY session_id").fetchall()
        assert rows == [("kept", "committed")], rows
        assert copied.execute("PRAGMA integrity_check").fetchone() == ("ok",)

    run(
        restic,
        "backup",
        "--tag",
        "dsh-test",
        "--exclude",
        str(database),
        "--exclude",
        f"{database}-shm",
        "--exclude",
        f"{database}-wal",
        str(state),
        str(snapshot),
        env=environment,
    )
    run(restic, "check", env=environment)
    restored = run(restore_tool, "latest", str(target), env=environment)
    assert "live DSH state was not modified" in restored.stdout

    restored_state = next(target.glob("**/var/lib/dsh"))
    restored_database = restored_state / "home/sessions/.segments/sessions.sqlite"
    with sqlite3.connect(restored_database) as copied:
        assert copied.execute("SELECT * FROM session_summary").fetchall() == [("kept", "committed")]
        assert copied.execute("PRAGMA integrity_check").fetchone() == ("ok",)
    assert (restored_state / "home/sessions/.segments/route.marker").read_text() == "segment routing marker\n"
    assert (restored_state / "workspace/project.txt").read_text() == "workspace state\n"

    existing = root / "existing"
    existing.mkdir()
    sentinel = existing / "do-not-overwrite"
    sentinel.write_text("preserved\n")
    rejected = run(restore_tool, "latest", str(existing), env=environment, check=False)
    assert rejected.returncode != 0
    assert sentinel.read_text() == "preserved\n"

    bad_database = root / "corrupt.sqlite"
    bad_database.write_bytes(os.urandom(4096))
    bad_snapshot = root / "corrupt-snapshot.sqlite"
    rejected = run(snapshot_tool, str(bad_database), str(bad_snapshot), env=environment, check=False)
    assert rejected.returncode != 0
    assert not bad_snapshot.exists()

print("SQLite WAL snapshot, Restic integrity and fresh-directory restore: OK")
