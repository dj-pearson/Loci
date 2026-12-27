#!/bin/bash
# restore.sh - restores a backup made by backup.sh, or proves that one can be (US-250).
#
#   restore.sh --check [source]                  restore into a scratch database, compare
#                                                it with the backup, then drop it
#   restore.sh --db NAME [--storage-dir DIR] [source]
#                                                restore into a NEW database, and put the
#                                                recordings in DIR
#
# source is one of:
#   --latest       the newest backup in BACKUP_REMOTE (default)
#   --name NAME    that backup in BACKUP_REMOTE
#   --file PATH    a backup already on this machine
#
# The age private key is read from BACKUP_AGE_IDENTITY_FILE, or from standard input, so
# that it never has to be written to the server:
#   docker exec -i <backup container> bash restore.sh --db lociate_restored < key.txt
#
# Connection comes from PGHOST, PGUSER and PGPASSWORD; needs a superuser. An existing
# database is never overwritten. LAUNCH_RUNBOOK.md section 8.8 has the whole recovery.

set -euo pipefail
umask 077

# shellcheck source=scripts/backup-common.sh
source "$(cd "$(dirname "$0")" && pwd)/backup-common.sh"

fail() { echo "restore: $*" >&2; exit 1; }
usage() { sed -n '4,17s/^# \{0,1\}//p' "$0" >&2; exit 2; }

check=false target="" storage_dir="" file="" name=""
while [ $# -gt 0 ]; do
    case "$1" in
        --check) check=true; shift; continue ;;
        --latest) shift; continue ;;
    esac
    [ -n "${2:-}" ] || usage
    case "$1" in
        --db) target="$2" ;;
        --storage-dir) storage_dir="$2" ;;
        --name) name="$2" ;;
        --file) file="$2" ;;
        *) usage ;;
    esac
    shift 2
done
if $check; then
    [ -z "$target$storage_dir" ] || usage
    target="lociate_check_$$"
fi
[[ "$target" =~ ^[a-z_][a-z0-9_]{0,62}$ ]] || usage
[ -z "$storage_dir" ] || [ -d "$storage_dir" ] || fail "$storage_dir is not a directory"
[ -z "$file" ] || [ -f "$file" ] || fail "$file does not exist"

admin() { psql --no-psqlrc -qtAX -v ON_ERROR_STOP=1 --dbname=postgres "$@"; }
db() { psql --no-psqlrc -qtAX -v ON_ERROR_STOP=1 --dbname="$target" "$@"; }

exists="$(admin -c "SELECT 1 FROM pg_database WHERE datname = '$target'")" \
    || fail "cannot connect to the database server"
[ -z "$exists" ] || fail "database $target already exists; choose a new name"

work="$(mktemp -d)"
created=false
finished=false
finish() {
    local status=$?
    rm -rf "${work:?}"
    # Only ever the database this run created.
    if $created && { $check || ! $finished; }; then
        admin -c "DROP DATABASE IF EXISTS $target WITH (FORCE)" || status=1
    fi
    exit "$status"
}
trap finish EXIT

# MARK: - Fetch and decrypt

if [ -z "$file" ]; then
    [ -n "${BACKUP_REMOTE:-}" ] || fail "BACKUP_REMOTE is not set; use --file for a local backup"
    if [ -z "$name" ]; then
        names="$(remote_list)" || fail "cannot list $BACKUP_REMOTE"
        name="$(tail -n 1 <<<"$names")"
        [ -n "$name" ] || fail "no backups in $BACKUP_REMOTE"
    fi
    file="$work/backup.age"
    remote_get "$name" "$file" || fail "cannot fetch $name"
fi
echo "restoring ${name:-$file} into $target"

mkdir "$work/bundle"
age --decrypt --identity "${BACKUP_AGE_IDENTITY_FILE:--}" "$file" \
    | tar --extract --xattrs --xattrs-include='user.*' --directory="$work/bundle" \
    || fail "cannot decrypt or unpack the backup"
for part in db.dump globals.sql manifest.tsv storage; do
    [ -e "$work/bundle/$part" ] || fail "the backup has no $part"
done

# MARK: - Roles

# Only roles this server lacks. Existing ones, with their passwords, stay as they are.
missing_roles=()
while read -r role; do
    found="$(admin -c "SELECT 1 FROM pg_roles WHERE rolname = '$role'")"
    [ -n "$found" ] || missing_roles+=("$role")
done < <(sed -nE 's/^CREATE ROLE ([a-z_][a-z0-9_]*);$/\1/p' "$work/bundle/globals.sql")
# Every role before any membership, which can name two of them.
for kind in "(CREATE|ALTER) ROLE" "GRANT .* TO"; do
    for role in ${missing_roles[@]+"${missing_roles[@]}"}; do
        { grep -E "^$kind $role( .*)?;$" "$work/bundle/globals.sql" || true; } | admin
    done
done
if [ ${#missing_roles[@]} -gt 0 ]; then
    echo "created roles without passwords: ${missing_roles[*]}"
fi

# MARK: - Database

admin -c "CREATE DATABASE $target TEMPLATE template0"
created=true
pg_restore --exit-on-error --dbname="$target" "$work/bundle/db.dump" || fail "pg_restore failed"
db -c "ANALYZE"

db -c "$ROW_COUNTS_SQL" >"$work/restored.tsv"
if ! diff "$work/bundle/manifest.tsv" "$work/restored.tsv" >&2; then
    fail "row counts differ from the backup (< backup, > restored)"
fi
echo "ok: $(awk '{n += $2} END {print NR " tables and " n+0 " rows match the backup"}' "$work/restored.tsv")"

# MARK: - Recordings

find "$work/bundle/storage" -type f >"$work/files"
db -c "SELECT concat_ws('/', bucket_id, name, version) FROM storage.objects" >"$work/objects"
missing=0
objects=0
while IFS= read -r object; do
    objects=$((objects + 1))
    if ! grep -qF "/$object" "$work/files"; then
        echo "missing: $object" >&2
        missing=$((missing + 1))
    fi
done <"$work/objects"
if [ "$missing" -eq 0 ]; then
    echo "ok: all $objects recordings are in the backup"
elif [ "$missing" -eq "$objects" ]; then
    fail "the backup holds none of the $objects recordings"
else
    # Expected for a note deleted while the backup ran, and for nothing else.
    echo "WARNING: $missing of $objects recordings are not in the backup" >&2
fi

if [ -n "$storage_dir" ]; then
    # Adds and replaces; never deletes what is already there.
    tar --create --xattrs --xattrs-include='user.*' --directory="$work/bundle/storage" . \
        | tar --extract --xattrs --xattrs-include='user.*' --directory="$storage_dir"
    echo "ok: recordings copied to $storage_dir"
fi

finished=true
if $check; then echo "ok: this backup can be restored"; else echo "restored into $target"; fi
