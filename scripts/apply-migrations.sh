#!/bin/bash
# apply-migrations.sh: the migration runner.
#
# This is the reference implementation. Other apps copy this file as it is and point
# MIGRATIONS_DIR at their own folder; everything app-specific lives in the migrations.
#
# What it does
#   Applies every numbered file in MIGRATIONS_DIR (NNN_name.sql, in name order) that the
#   ledger does not list yet. Each file runs in its own transaction, together with the
#   INSERT of its ledger row, so a file is either fully applied and recorded or not at
#   all. The run stops at the first failure. It refuses to run at all when a file that
#   was already applied has changed since, because the database and the repository then
#   disagree about the schema.
#
#   A session-level advisory lock, pg_advisory_lock(hashtextextended('schema_migrations', 0)),
#   is held for the whole run, so two deploys that start together apply each file once:
#   the second waits, then finds nothing left to do.
#
# Usage
#   scripts/apply-migrations.sh                       apply pending migrations
#   scripts/apply-migrations.sh --dry-run             list pending migrations, change nothing
#   scripts/apply-migrations.sh --status              every file and its ledger state
#   scripts/apply-migrations.sh --baseline            record pending files as applied WITHOUT
#                                                     running them (for a database whose
#                                                     schema was built some other way)
#   scripts/apply-migrations.sh --verify-idempotent   CI only, on a scratch database: see below
#
#   Connection: DATABASE_URL if set, otherwise the PG* variables (PGHOST, PGPORT, PGUSER,
#   PGPASSWORD, PGDATABASE). Needs psql 11 or newer; --verify-idempotent also needs pg_dump.
#
#   MIGRATIONS_DIR      folder of NNN_name.sql files (default: backend/migrations)
#   MIGRATIONS_LOCK_TIMEOUT
#                       how long to wait for another run's lock (default 10min, any
#                       PostgreSQL interval; 0 waits forever)
#
#   Exit status: 0 success, 1 a migration failed or an applied file changed, 2 bad usage.
#
# The ledger
#   public.schema_migrations, created by this script on first use:
#
#     filename    TEXT PRIMARY KEY                      file name, e.g. 001_create_users.sql
#     checksum    TEXT NOT NULL                         sha256 of the file's bytes, hex
#     applied_at  TIMESTAMPTZ NOT NULL DEFAULT now()    when its transaction ran
#     applied_by  TEXT NOT NULL DEFAULT current_user    role that ran it
#
#   Row security is on and there are no policies, so the API roles cannot read it.
#   One row per applied file; rows are never updated by this script.
#
# Rules for migration files
#   - Idempotent: running a file a second time succeeds and changes nothing. Use
#     IF NOT EXISTS, CREATE OR REPLACE, DROP ... IF EXISTS before CREATE POLICY and
#     CREATE TRIGGER, ON CONFLICT DO NOTHING, and DO blocks that check the catalog
#     before adding a constraint or moving data. A one-time data move runs only while
#     the old shape is still there.
#   - No BEGIN, COMMIT or ROLLBACK: the runner owns the transaction. Nothing that cannot
#     run in a transaction (CREATE INDEX CONCURRENTLY, VACUUM).
#   - Never edit a file after it has been applied anywhere that matters. Add the next
#     number instead.
#
# --verify-idempotent
#   Refuses unless the ledger is empty and public holds no tables of its own, so it can
#   only run on a scratch database that has had its prerequisites set up (for Lociate,
#   backend/init and the auth/storage stand-ins). Then:
#     1. applies each file, fingerprints the database (pg_dump of the schema and of the
#        data, ledger excluded), applies the same file again and requires the same
#        fingerprint;
#     2. runs every file again in order, directly, and requires the fingerprint the
#        first pass ended with;
#     3. runs each file once more on its own against the finished schema, inside a
#        transaction that is rolled back, and requires it to succeed.
#   The ledger ends up recording every file, so a normal run afterwards applies nothing.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
MIGRATIONS_DIR="${MIGRATIONS_DIR:-$REPO_ROOT/backend/migrations}"
LOCK_TIMEOUT="${MIGRATIONS_LOCK_TIMEOUT:-10min}"
LEDGER="public.schema_migrations"
[[ "$LOCK_TIMEOUT" =~ ^[0-9]+[a-z]*$ ]] || { echo "MIGRATIONS_LOCK_TIMEOUT must look like 10min, 30s or 0" >&2; exit 2; }
LOCK_KEY="hashtextextended('schema_migrations', 0)"
LEDGER_DDL="
CREATE TABLE IF NOT EXISTS $LEDGER (
    filename    TEXT PRIMARY KEY,
    checksum    TEXT NOT NULL,
    applied_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    applied_by  TEXT NOT NULL DEFAULT current_user
);
COMMENT ON TABLE $LEDGER IS
    'Applied migration ledger, maintained by scripts/apply-migrations.sh.';
ALTER TABLE $LEDGER ENABLE ROW LEVEL SECURITY;"

usage() {
    sed -n '/^# Usage/,/^# The ledger/p' "$0" | sed '$d; s/^# \{0,1\}//'
}

MODE="apply"
case "${1:-}" in
    "")                  MODE="apply" ;;
    --dry-run)           MODE="dry-run" ;;
    --status)            MODE="status" ;;
    --baseline)          MODE="baseline" ;;
    --verify-idempotent) MODE="verify" ;;
    -h|--help)           usage; exit 0 ;;
    *)
        echo "Unknown argument: $1" >&2
        usage >&2
        exit 2
        ;;
esac
if [ $# -gt 1 ]; then
    echo "Give at most one mode." >&2
    exit 2
fi

if [ -n "${DATABASE_URL:-}" ]; then
    CONN=("$DATABASE_URL")
else
    CONN=()
fi
PSQL=(psql "${CONN[@]+"${CONN[@]}"}" --no-psqlrc --quiet -v ON_ERROR_STOP=1)

q() { "${PSQL[@]}" -tAc "$1"; }
die() { echo "ERROR: $*" >&2; exit 1; }

checksum() {
    # sha256sum on Linux, shasum on macOS; operators run this from both.
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | cut -d' ' -f1
    else
        shasum -a 256 "$1" | cut -d' ' -f1
    fi
}

# ---------------------------------------------------------------------------
# The files
# ---------------------------------------------------------------------------
[ -d "$MIGRATIONS_DIR" ] || die "no migrations folder at $MIGRATIONS_DIR"
case "$MIGRATIONS_DIR" in
    *"'"*) die "the migrations path must not contain a single quote: $MIGRATIONS_DIR" ;;
esac

shopt -s nullglob
files=("$MIGRATIONS_DIR"/[0-9]*.sql)
shopt -u nullglob
[ ${#files[@]} -gt 0 ] || die "no migrations found in $MIGRATIONS_DIR"

names=()
sums=()
for file in "${files[@]}"; do
    name="$(basename "$file")"
    # Names go into SQL literals and psql commands, so keep them plain.
    [[ "$name" =~ ^[0-9A-Za-z_.-]+$ ]] || die "migration file name has unexpected characters: $name"
    # The runner owns the transaction. A file's own COMMIT would commit half of it.
    # (PL/pgSQL's BEGIN and END never stand alone with a semicolon.)
    if grep -Eiq '^[[:space:]]*(BEGIN|COMMIT|ROLLBACK|START[[:space:]]+TRANSACTION)([[:space:]]+(TRANSACTION|WORK))?[[:space:]]*;' "$file"; then
        die "$name contains its own BEGIN, COMMIT or ROLLBACK; the runner wraps each file in a transaction"
    fi
    names+=("$name")
    sums+=("$(checksum "$file")")
done
total=${#names[@]}

# ---------------------------------------------------------------------------
# The ledger, read without creating anything
# ---------------------------------------------------------------------------
read_ledger() {
    if [ "$(q "SELECT to_regclass('$LEDGER') IS NOT NULL")" = "t" ]; then
        q "SELECT filename || '|' || checksum || '|' || to_char(applied_at, 'YYYY-MM-DD HH24:MI') || '|' || applied_by
           FROM $LEDGER ORDER BY filename"
    fi
}
ledger="$(read_ledger)"

# Field 2 (checksum) or 3 (applied_at) of a file's ledger row, empty when it has none.
ledger_field() { awk -F'|' -v n="$1" -v f="$2" '$1 == n { print $f }' <<<"$ledger"; }

pending=()
pending_sums=()
drifted=()
for i in "${!names[@]}"; do
    recorded="$(ledger_field "${names[$i]}" 2)"
    if [ -z "$recorded" ]; then
        pending+=("${names[$i]}")
        pending_sums+=("${sums[$i]}")
    elif [ "$recorded" != "${sums[$i]}" ]; then
        drifted+=("${names[$i]}")
    fi
done
applied_before=$(( total - ${#pending[@]} ))

# Rows whose file is gone: worth a warning, not a stop.
orphans=()
while IFS='|' read -r name _; do
    [ -n "$name" ] || continue
    found=0
    for n in "${names[@]}"; do [ "$n" = "$name" ] && found=1 && break; done
    [ $found -eq 1 ] || orphans+=("$name")
done <<<"$ledger"

if [ "$MODE" = "status" ]; then
    echo "Ledger $LEDGER, migrations in $MIGRATIONS_DIR"
    for i in "${!names[@]}"; do
        name="${names[$i]}"
        recorded="$(ledger_field "$name" 2)"
        if [ -z "$recorded" ]; then
            printf '  %-8s %-16s  %s\n' pending "" "$name"
        elif [ "$recorded" != "${sums[$i]}" ]; then
            printf '  %-8s %-16s  %s  (file differs from what was applied)\n' CHANGED "$(ledger_field "$name" 3)" "$name"
        else
            printf '  %-8s %-16s  %s\n' applied "$(ledger_field "$name" 3)" "$name"
        fi
    done
    for name in "${orphans[@]+"${orphans[@]}"}"; do
        printf '  %-8s %-16s  %s  (in the ledger, no such file)\n' missing "" "$name"
    done
    echo "$total migrations: $applied_before applied, ${#pending[@]} pending, ${#drifted[@]} changed."
    exit 0
fi

for name in "${orphans[@]+"${orphans[@]}"}"; do
    echo "WARNING: the ledger lists $name, which is not in $MIGRATIONS_DIR" >&2
done

if [ ${#drifted[@]} -ne 0 ]; then
    echo "ERROR: these migrations were already applied but their contents have changed:" >&2
    for name in "${drifted[@]}"; do
        echo "  - $name" >&2
    done
    cat >&2 <<'EOF'

Never edit an applied migration. Add a new numbered migration that makes the change
forward. If the edit was cosmetic and the schema is genuinely unchanged, update the
ledger deliberately:
  UPDATE public.schema_migrations SET checksum = '<new>' WHERE filename = '<name>';
Nothing was applied.
EOF
    exit 1
fi

# ---------------------------------------------------------------------------
# --verify-idempotent
# ---------------------------------------------------------------------------
if [ "$MODE" = "verify" ]; then
    command -v pg_dump >/dev/null 2>&1 || die "--verify-idempotent needs pg_dump"
    [ -z "$ledger" ] || die "--verify-idempotent needs a scratch database, and this one has a ledger with rows in it"
    own_tables="$(q "SELECT string_agg(c.relname, ', ') FROM pg_class c
        WHERE c.relnamespace = 'public'::regnamespace AND c.relkind IN ('r', 'p', 'v', 'm')
          AND c.relname <> 'schema_migrations'
          AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.objid = c.oid AND d.deptype = 'e')")"
    [ -z "$own_tables" ] || die "--verify-idempotent needs a scratch database, and public already has: $own_tables"

    work="$(mktemp -d)"
    trap 'rm -rf "$work"' EXIT

    # Schema, then data with each table's rows sorted: a rewrite that leaves every value
    # as it was moves rows on disk, which is not a change. pg_dump 17+ adds a random
    # \restrict key to every dump.
    fingerprint() {
        {
            pg_dump "${CONN[@]+"${CONN[@]}"}" --schema-only
            pg_dump "${CONN[@]+"${CONN[@]}"}" --data-only --exclude-table-data="$LEDGER" | awk '
                /^COPY / { print; fflush(); rows = 1; next }
                rows && /^\\\.$/ { close("LC_ALL=C sort"); print; rows = 0; next }
                rows { print | "LC_ALL=C sort"; next }
                { print }'
        } | grep -Ev '^\\(un)?restrict ' >"$1"
    }

    # Explicit BEGIN and COMMIT: before psql 15, --single-transaction ignored -c.
    run_file() {
        "${PSQL[@]}" -c "SET client_min_messages = warning" -c "BEGIN" -f "$1" "${@:2}" -c "COMMIT" >/dev/null
    }

    compare() {
        if ! diff -u "$1" "$2" >"$work/diff"; then
            echo "FAILED"
            echo "  $3 The difference:" >&2
            head -n 60 "$work/diff" >&2
            exit 1
        fi
    }

    q "$LEDGER_DDL" >/dev/null

    echo "1. Each file twice in a row ($total files)"
    for i in "${!names[@]}"; do
        name="${names[$i]}"
        printf '  %s ... ' "$name"
        run_file "$MIGRATIONS_DIR/$name" \
            -c "INSERT INTO $LEDGER (filename, checksum) VALUES ('$name', '${sums[$i]}')" \
            || { echo "FAILED on the first run"; exit 1; }
        fingerprint "$work/once"
        run_file "$MIGRATIONS_DIR/$name" || { echo "FAILED on the second run"; exit 1; }
        fingerprint "$work/twice"
        compare "$work/once" "$work/twice" "Running $name a second time changed the database."
        echo "ok"
    done

    echo "2. Every file again, in order, on the finished schema"
    fingerprint "$work/before"
    for name in "${names[@]}"; do
        run_file "$MIGRATIONS_DIR/$name" || { echo "  $name FAILED"; exit 1; }
    done
    fingerprint "$work/after"
    printf '  all %s files ... ' "$total"
    compare "$work/before" "$work/after" "Running every file again changed the database."
    echo "ok"

    echo "3. Each file alone on the finished schema (rolled back)"
    for name in "${names[@]}"; do
        printf '  %s ... ' "$name"
        "${PSQL[@]}" -c "SET client_min_messages = warning" -c "BEGIN" \
            -f "$MIGRATIONS_DIR/$name" -c "ROLLBACK" >/dev/null \
            || { echo "FAILED"; exit 1; }
        echo "ok"
    done

    echo "Idempotent: all $total migrations."
    exit 0
fi

# ---------------------------------------------------------------------------
# Plan
# ---------------------------------------------------------------------------
if [ ${#pending[@]} -eq 0 ]; then
    echo "Up to date: $total migrations applied, 0 pending."
    exit 0
fi

echo "Pending migrations (${#pending[@]} of $total):"
for name in "${pending[@]}"; do
    echo "  $name"
done

if [ "$MODE" = "dry-run" ]; then
    echo ""
    echo "Dry run: nothing applied. $applied_before applied, ${#pending[@]} pending."
    exit 0
fi

# ---------------------------------------------------------------------------
# Apply (or baseline), in one session that holds the lock throughout
# ---------------------------------------------------------------------------
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
script="$work/run.sql"
out="$work/out"
# One line of the psql script, as given: echo would read the backslashes of psql commands.
emit() { printf '%s\n' "$*"; }

{
    emit '\set ON_ERROR_STOP 1'
    emit '\set QUIET 1'
    emit "SET client_min_messages = warning;"
    emit "SET lock_timeout = '$LOCK_TIMEOUT';"
    emit "SELECT pg_try_advisory_lock($LOCK_KEY) AS got_lock \\gset"
    emit '\if :got_lock'
    emit '\else'
    emit "  \\echo 'Another migration run holds the lock; waiting for it (up to $LOCK_TIMEOUT).'"
    emit "  SELECT pg_advisory_lock($LOCK_KEY) AS waited \\gset"
    emit '\endif'
    emit "RESET lock_timeout;"
    emit "$LEDGER_DDL"

    # Check again under the lock: another run may have applied files since the plan.
    emit "CREATE TEMP TABLE migration_files (filename TEXT PRIMARY KEY, checksum TEXT NOT NULL);"
    emit "INSERT INTO migration_files VALUES"
    for i in "${!names[@]}"; do
        sep=","; [ "$i" -eq $(( total - 1 )) ] && sep=";"
        emit "    ('${names[$i]}', '${sums[$i]}')$sep"
    done
    cat <<SQL
DO \$\$
DECLARE
    changed TEXT;
BEGIN
    SELECT string_agg(l.filename, ', ' ORDER BY l.filename) INTO changed
    FROM $LEDGER l JOIN migration_files f USING (filename)
    WHERE l.checksum <> f.checksum;
    IF changed IS NOT NULL THEN
        RAISE EXCEPTION 'applied migrations have changed since: %', changed;
    END IF;
END
\$\$;
DROP TABLE migration_files;
SQL

    for i in "${!pending[@]}"; do
        name="${pending[$i]}"
        sum="${pending_sums[$i]}"
        emit "SELECT NOT EXISTS (SELECT 1 FROM $LEDGER WHERE filename = '$name') AS todo \\gset"
        emit '\if :todo'
        if [ "$MODE" = "baseline" ]; then
            emit "  INSERT INTO $LEDGER (filename, checksum) VALUES ('$name', '$sum');"
            emit "  \\echo '  baselined $name'"
        else
            emit "  \\echo -n '  applying $name ... '"
            emit "  BEGIN;"
            emit "  \\o /dev/null"
            emit "  \\i '$MIGRATIONS_DIR/$name'"
            emit "  \\o"
            emit "  INSERT INTO $LEDGER (filename, checksum) VALUES ('$name', '$sum');"
            emit "  COMMIT;"
            emit "  \\echo 'ok'"
            # Nothing a file sets for its session carries into the next one.
            emit "  RESET ALL;"
            emit "  RESET ROLE;"
            emit "  RESET SESSION AUTHORIZATION;"
            emit "  SET client_min_messages = warning;"
        fi
        emit '\else'
        emit "  \\echo '  $name: applied by another run meanwhile, skipped'"
        emit '\endif'
    done
    if [ "$MODE" = "apply" ]; then
        # PostgREST caches the schema; tell a running one to read it again.
        emit "NOTIFY pgrst, 'reload schema';"
    fi
} >"$script"

echo ""
status=0
"${PSQL[@]}" -f "$script" | tee "$out" || status=$?

done_now=$(grep -Ec '^  (applying .* \.\.\. ok|baselined )' "$out" || true)
skipped=$(grep -c ': applied by another run meanwhile, skipped$' "$out" || true)
left=$(( ${#pending[@]} - done_now - skipped ))

echo ""
if [ "$status" -ne 0 ]; then
    failed="$(grep -Eo '^  applying [^ ]+ \.\.\. $' "$out" | tail -n 1 | awk '{print $2}' || true)"
    if [ -n "$failed" ]; then
        echo "FAILED on $failed. Its transaction was rolled back and it has no ledger row." >&2
    else
        echo "FAILED outside any migration file (see the error above)." >&2
    fi
    echo "Stopped: $done_now applied in this run, $left not applied. Fix the cause and run again." >&2
    exit 1
fi

if [ "$MODE" = "baseline" ]; then
    echo "Baselined $done_now migration(s) without running them; $(( applied_before + done_now + skipped )) of $total recorded."
elif [ "$done_now" -eq 0 ]; then
    echo "Up to date: $total migrations applied, 0 pending ($skipped applied by another run while this one waited)."
else
    echo "Applied $done_now migration(s); $(( applied_before + done_now + skipped )) of $total applied, 0 pending."
fi
