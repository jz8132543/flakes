# shellcheck shell=bash
set -euo pipefail

if (($# != 2)); then
        printf 'usage: dsh-restore SNAPSHOT NEW_DIRECTORY\n' >&2
        exit 64
fi

snapshot=$1
target=$(realpath -m -- "$2")
case $target in
/ | /var/lib/dsh | /var/lib/dsh/*)
        printf 'refusing a restore destination inside the live DSH state path\n' >&2
        exit 1
        ;;
esac
if [[ -e $target || -L $target ]]; then
        printf 'restore destination already exists; refusing to overwrite it\n' >&2
        exit 1
fi

if [[ -z ${RESTIC_REPOSITORY:-} ]]; then
        export RESTIC_REPOSITORY=$DSH_RESTIC_REPOSITORY
fi
if [[ -z ${RESTIC_PASSWORD:-} && -z ${RESTIC_PASSWORD_COMMAND:-} && -z ${RESTIC_PASSWORD_FILE:-} ]]; then
        export RESTIC_PASSWORD_FILE=$DSH_RESTIC_PASSWORD_FILE
fi

mkdir -m 0700 -- "$target"
restic restore "$snapshot" --target "$target"

mapfile -t snapshot_databases < <(
        find "$target" -type f -path '*/run/restic-backups-dsh/dsh/sessions.sqlite' -print
)
mapfile -t dsh_roots < <(find "$target" -type d -path '*/var/lib/dsh' -print)
if ((${#snapshot_databases[@]} != 1 || ${#dsh_roots[@]} != 1)); then
        printf 'restored snapshot does not contain one DSH root and one SQLite snapshot\n' >&2
        exit 1
fi

restored_database=${dsh_roots[0]}/home/sessions/.segments/sessions.sqlite
if [[ -e $restored_database || -L $restored_database ]]; then
        printf 'restored DSH database path is already occupied\n' >&2
        exit 1
fi
install -d -m 0700 -- "$(dirname -- "$restored_database")"
mv -- "${snapshot_databases[0]}" "$restored_database"
integrity=$(sqlite3 "$restored_database" 'PRAGMA integrity_check;')
if [[ $integrity != ok ]]; then
        printf 'restored DSH SQLite database failed its integrity check\n' >&2
        exit 1
fi

printf 'Restored snapshot %s under %s; live DSH state was not modified.\n' "$snapshot" "$target"
