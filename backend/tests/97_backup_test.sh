#!/bin/bash
# US-250: backup.sh and restore.sh, for real, against the seeded test database.
set -euo pipefail

SCRIPTS="$(cd "$(dirname "$0")/../../scripts" && pwd)"
RESTORED_DB="${TEST_DB}_restored"
WORK="$(mktemp -d)"
export PGDATABASE="$TEST_DB"

admin() { psql --dbname=postgres --no-psqlrc --quiet -v ON_ERROR_STOP=1 -tA "$@"; }
sql() { psql --dbname="$1" --no-psqlrc --quiet -v ON_ERROR_STOP=1 -tA -c "$2"; }
fail() { echo "ASSERTION FAILED: $*" >&2; exit 1; }
cleanup() {
    admin -c "DROP DATABASE IF EXISTS $RESTORED_DB WITH (FORCE)"
    rm -rf "${WORK:?}"
}
trap cleanup EXIT
admin -c "DROP DATABASE IF EXISTS $RESTORED_DB WITH (FORCE)"

for tool in age age-keygen; do
    command -v "$tool" >/dev/null || fail "$tool is not installed"
done

# MARK: - Fixture: the seeded rows, one recording, and a key pair

mkdir "$WORK/storage" "$WORK/remote" "$WORK/bin" "$WORK/tmp"
export TMPDIR="$WORK/tmp"
age-keygen -o "$WORK/key.txt" 2>/dev/null
export BACKUP_AGE_RECIPIENT BACKUP_REMOTE="$WORK/remote" BACKUP_STORAGE_DIR="$WORK/storage"
BACKUP_AGE_RECIPIENT="$(age-keygen -y "$WORK/key.txt")"

object="$(sql "$TEST_DB" "INSERT INTO storage.objects (bucket_id, name, version)
    SELECT 'loci-audio', user_id || '/' || id || '.m4a', 'v1' FROM public.loci ORDER BY id LIMIT 1
    ON CONFLICT (bucket_id, name) DO UPDATE SET version = 'v1' RETURNING name || '/' || version")"
mkdir -p "$WORK/storage/stub/loci-audio/$(dirname "$object")"
echo "PLAINTEXT-RECORDING" >"$WORK/storage/stub/loci-audio/$object"

backup() { bash "$SCRIPTS/backup.sh" >"$WORK/log" 2>&1; }
restore() { bash "$SCRIPTS/restore.sh" "$@" <"$WORK/key.txt" >"$WORK/log" 2>&1; }
remote() { find "$WORK/remote" -type f | wc -l | tr -d ' '; }
days_ago() { date -u -d "$1 days ago" +lociate-%Y%m%dT%H%M%SZ.tar.age; }

# MARK: - Round trip

backup || { cat "$WORK/log" >&2; fail "backup.sh failed"; }
file="$(find "$WORK/remote" -name 'lociate-*.tar.age')"
[ "$(remote)" = 1 ] || fail "expected one file in the remote"
[ "$(head -c 21 "$file")" = "age-encryption.org/v1" ] || fail "the backup is not encrypted"
if grep -qa 'PLAINTEXT-RECORDING\|alice@example.com' "$file"; then fail "the backup is readable"; fi
echo "ok: backup.sh stores one encrypted file"

restore --db "$RESTORED_DB" --storage-dir "$WORK/tmp" || { cat "$WORK/log" >&2; fail "restore.sh failed"; }
for table in public.users public.loci public.households public.household_members auth.users storage.objects; do
    want="$(sql "$TEST_DB" "SELECT count(*) || ' ' || md5(string_agg(t::text, '|' ORDER BY t::text)) FROM $table t")"
    got="$(sql "$RESTORED_DB" "SELECT count(*) || ' ' || md5(string_agg(t::text, '|' ORDER BY t::text)) FROM $table t")"
    [ -n "$want" ] && [ "$want" = "$got" ] || fail "$table differs: '$want' became '$got'"
done
cmp "$WORK/storage/stub/loci-audio/$object" "$WORK/tmp/stub/loci-audio/$object"
echo "ok: restore.sh brings back the same rows and the recording"

privileges="SELECT string_agg(format('%s %s %s', c.oid::regclass, c.relrowsecurity, c.relacl), ' ' ORDER BY c.oid::regclass::text)
    FROM pg_class c WHERE c.relnamespace IN ('public'::regnamespace, 'storage'::regnamespace) AND c.relkind = 'r'"
[ "$(sql "$TEST_DB" "$privileges")" = "$(sql "$RESTORED_DB" "$privileges")" ] || fail "grants or row security differ"
policies="SELECT count(*) || md5(string_agg(p::text, '|' ORDER BY p::text)) FROM pg_policies p"
[ "$(sql "$TEST_DB" "$policies")" = "$(sql "$RESTORED_DB" "$policies")" ] || fail "policies differ"
echo "ok: grants, row security and policies come back too"

if restore --db "$RESTORED_DB"; then fail "restore.sh wrote into an existing database"; fi
restore --check || { cat "$WORK/log" >&2; fail "restore.sh --check failed"; }
[ "$(admin -c "SELECT count(*) FROM pg_database WHERE datname LIKE 'lociate_check_%'")" = 0 ] \
    || fail "--check left its database behind"
echo "ok: an existing database is refused, and --check cleans up"

# MARK: - Failures leave nothing

# Runs backup.sh with one tool replaced by a failing one that first writes some output.
breaks() {
    printf '#!/bin/bash\n%s\n' "$2" >"$WORK/bin/$1"
    chmod +x "$WORK/bin/$1"
    if PATH="$WORK/bin:$PATH" backup; then fail "backup.sh succeeded although $1 failed"; fi
    find "$WORK/bin" -type f -delete
    [ "$(remote)" = 1 ] || fail "a failing $1 left something in the remote"
    [ -z "$(find "$WORK/tmp" -maxdepth 1 -name 'tmp.*')" ] || fail "a failing $1 left temporary files"
}
# shellcheck disable=SC2016
breaks pg_dump 'for a; do case $a in --file=*) echo half >"${a#--file=}";; esac; done; exit 1'
breaks age 'head -c 100; exit 1'
# shellcheck disable=SC2016
breaks cp 'echo half >"$2"; exit 1'
if PGDATABASE=no_such_database backup; then fail "backup.sh succeeded without a database"; fi
if BACKUP_AGE_RECIPIENT="" backup; then fail "backup.sh ran without a key"; fi
if BACKUP_AGE_RECIPIENT="$(tail -n 1 "$WORK/key.txt")" backup; then fail "backup.sh took a private key"; fi
echo "ok: a failed dump, encryption or upload exits non-zero and leaves nothing"

# A backup whose row counts do not match what it restores to is rejected.
mkdir "$WORK/edit"
age -d -i "$WORK/key.txt" "$file" | tar -xf - -C "$WORK/edit"
sed -i 's/^public.loci\t.*/public.loci\t999/' "$WORK/edit/manifest.tsv"
tar -cf - -C "$WORK/edit" . | age -r "$BACKUP_AGE_RECIPIENT" -o "$WORK/edited.age"
if restore --check --file "$WORK/edited.age"; then fail "a mismatched row count passed"; fi
grep -q 'row counts differ' "$WORK/log" || fail "wrong reason: $(cat "$WORK/log")"
echo "ok: restore.sh notices a table that lost rows"

# MARK: - Retention

for age in $(seq 1 40); do touch "$WORK/remote/$(days_ago "$age")"; done
touch "$WORK/remote/someone-elses-file"
backup || { cat "$WORK/log" >&2; fail "backup.sh failed"; }
[ -e "$WORK/remote/someone-elses-file" ] || fail "a foreign file was deleted"
for age in 1 2 3 4 5 6; do
    [ -n "$(find "$WORK/remote" -name "$(days_ago "$age" | cut -c1-16)*")" ] || fail "the backup from $age days ago is gone"
done
oldest="$(find "$WORK/remote" -name 'lociate-*' | sort | head -n 1)"
[ "$(basename "$oldest" | cut -c9-16)" -ge "$(date -u -d '28 days ago' +%Y%m%d)" ] || fail "$oldest is over 28 days old"
weekly="$(find "$WORK/remote" -name 'lociate-*' | wc -l | tr -d ' ')"
[ "$weekly" -ge 11 ] && [ "$weekly" -le 15 ] || fail "$weekly backups are left"
echo "ok: 7 days are kept, then one a week, and nothing past 28 days"

touch "$WORK/remote/$(days_ago 31)"
if PGDATABASE=no_such_database backup; then fail "backup.sh succeeded without a database"; fi
[ -z "$(find "$WORK/remote" -name "$(days_ago 31 | cut -c1-16)*")" ] || fail "an expired backup outlived a failure"
echo "ok: expired backups go even when the new one fails"
