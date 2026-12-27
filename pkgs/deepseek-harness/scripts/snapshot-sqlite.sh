# shellcheck shell=bash
set -euo pipefail

if (($# != 2)); then
        printf 'usage: dsh-sqlite-snapshot DATABASE DESTINATION\n' >&2
        exit 64
fi

database=$1
destination=$2
if [[ ! -f $database || ! -r $database ]]; then
        printf 'DSH SQLite database is missing or unreadable\n' >&2
        exit 1
fi

destination_dir=$(dirname -- "$destination")
mkdir -p -- "$destination_dir"
rm -f -- "$destination"
temporary=$(mktemp "${destination}.XXXXXX")
trap 'rm -f -- "$temporary"' EXIT

python3 - "$database" "$temporary" <<'PY'
from pathlib import Path
import sqlite3
import sys

source_path, destination_path = sys.argv[1:]
source_uri = Path(source_path).resolve().as_uri() + "?mode=ro"
source = sqlite3.connect(source_uri, uri=True, timeout=5)
destination = sqlite3.connect(destination_path, timeout=5)
try:
    source.backup(destination, pages=256, sleep=0.05)
    result = destination.execute("PRAGMA integrity_check").fetchone()
    if result != ("ok",):
        raise RuntimeError(f"SQLite snapshot integrity check failed: {result!r}")
finally:
    destination.close()
    source.close()
PY

chmod 0600 -- "$temporary"
mv -f -- "$temporary" "$destination"
trap - EXIT
