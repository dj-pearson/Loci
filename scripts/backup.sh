#!/bin/bash
# backup.sh - encrypted, off-host backup of the database and the recordings (US-250).
#
# Writes one file, lociate-<UTC time>.tar.age, holding:
#   db.dump       pg_dump of the whole database, auth and storage schemas included.
#                 Without those, restored users could not sign in.
#   globals.sql   roles and memberships, without passwords
#   manifest.tsv  row count of every table, from the same snapshot as the dump
#   storage/      the recordings, with their extended attributes
#
# The database is dumped first and the files are copied after it, so a row in the dump
# has its recording unless someone deleted that note in between.
#
# Required:
#   PGHOST, PGUSER, PGPASSWORD, PGDATABASE   as for psql; needs a superuser
#   BACKUP_REMOTE          offsite:my-bucket/lociate, or a directory
#   BACKUP_AGE_RECIPIENT   public key, age1... The private key must not be on this host
#   BACKUP_STORAGE_DIR     where storage-api keeps the recordings
# Optional:
#   BACKUP_PING_URL        requested after a success; <url>/fail after a failure
#
# Retention: everything from the last 7 days, then the first backup of each week, and
# nothing older than 28 days. The privacy policy promises 30, so expired backups are
# removed even when the new backup fails.
#
# Exits non-zero, and leaves nothing behind, if any step fails.

set -euo pipefail
umask 077

# shellcheck source=scripts/backup-common.sh
source "$(cd "$(dirname "$0")" && pwd)/backup-common.sh"

DAY=86400
KEEP_ALL_DAYS=7
KEEP_WEEKLY_DAYS=28

fail() { echo "backup: $*" >&2; exit 1; }

ping_monitor() {
    [ -n "${BACKUP_PING_URL:-}" ] || return 0
    if command -v curl >/dev/null 2>&1; then
        curl -fsS -m 20 -o /dev/null "$BACKUP_PING_URL$1"
    else
        wget -q -T 20 -O /dev/null "$BACKUP_PING_URL$1"
    fi || echo "backup: could not reach BACKUP_PING_URL" >&2
}

work=""
finish() {
    local status=$?
    if [ -n "$work" ]; then rm -rf "${work:?}"; fi
    if [ "$status" -eq 0 ]; then ping_monitor ""; else ping_monitor /fail; fi
    exit "$status"
}
trap finish EXIT

for name in PGDATABASE BACKUP_REMOTE BACKUP_AGE_RECIPIENT BACKUP_STORAGE_DIR; do
    [ -n "${!name:-}" ] || fail "$name is not set"
done
[[ "$BACKUP_AGE_RECIPIENT" == age1* ]] \
    || fail "BACKUP_AGE_RECIPIENT must be an age public key, which starts with age1"
[ -d "$BACKUP_STORAGE_DIR" ] || fail "$BACKUP_STORAGE_DIR is not a directory"
if ! is_rclone; then mkdir -p "$BACKUP_REMOTE"; fi
[[ "$(tar --version 2>/dev/null)" == *"GNU tar"* ]] || fail "GNU tar is required"

# MARK: - Expire

now="$(date -u +%s)"
existing="$(remote_list)" || fail "cannot list $BACKUP_REMOTE"
for name in $existing; do
    if [ $((now - $(backup_epoch "$name"))) -gt $((KEEP_WEEKLY_DAYS * DAY)) ]; then
        remote_delete "$name" || fail "cannot delete expired $name"
        echo "expired $name"
    fi
done

# MARK: - Database

work="$(mktemp -d)"
bundle="$work/bundle"
mkdir "$bundle"
export PGCONNECT_TIMEOUT="${PGCONNECT_TIMEOUT:-15}"

# This session holds a snapshot open so that the dump and the row counts see the same
# data while users keep writing.
coproc HOLD { psql --no-psqlrc -qtAX -v ON_ERROR_STOP=1; }
hold_out="${HOLD[0]}"
hold_in="${HOLD[1]}"
echo "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY; SELECT pg_export_snapshot();" >&"$hold_in" \
    || fail "cannot connect to the database"
read -r -t 60 snapshot <&"$hold_out" || fail "cannot connect to the database"

pg_dump --format=custom --snapshot="$snapshot" --file="$bundle/db.dump" || fail "pg_dump failed"
psql --no-psqlrc -qtAX -v ON_ERROR_STOP=1 >"$bundle/manifest.tsv" <<SQL || fail "cannot count rows"
BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;
SET TRANSACTION SNAPSHOT '$snapshot';
$ROW_COUNTS_SQL;
COMMIT;
SQL
[ -s "$bundle/manifest.tsv" ] || fail "the database has no tables"
pg_dumpall --globals-only --no-role-passwords --file="$bundle/globals.sql" || fail "pg_dumpall failed"
exec {hold_in}>&-

# MARK: - Bundle, encrypt, upload

name="lociate-$(date -u +%Y%m%dT%H%M%SZ).tar.age"
set +e
tar --create --xattrs --xattrs-include='user.*' \
    --directory="$bundle" db.dump globals.sql manifest.tsv \
    --directory="$BACKUP_STORAGE_DIR" --transform='s,^\.,storage,' . \
    | age --encrypt --recipient "$BACKUP_AGE_RECIPIENT" --output "$work/$name"
results=("${PIPESTATUS[@]}")
set -e
# 1 means that a file changed or went away while tar was reading, which a live server does.
[ "${results[0]}" -le 1 ] || fail "tar failed"
[ "${results[1]}" -eq 0 ] || fail "encryption failed"

remote_put "$work/$name" "$name" || fail "upload failed"
echo "stored $name ($(wc -c <"$work/$name" | tr -d ' ') bytes, $(wc -l <"$bundle/manifest.tsv" | tr -d ' ') tables)"

# MARK: - Thin out to one a week

declare -A week_kept=()
for name in $(remote_list); do
    week="$(backup_week "$name")"
    if [ -z "${week_kept[$week]:-}" ]; then
        week_kept[$week]="$name"
    elif [ $((now - $(backup_epoch "$name"))) -gt $((KEEP_ALL_DAYS * DAY)) ]; then
        remote_delete "$name" || fail "cannot delete $name"
        echo "thinned $name"
    fi
done
