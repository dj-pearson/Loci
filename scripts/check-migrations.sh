#!/bin/bash
# check-migrations.sh: what CI proves about the migrations and their runner, on scratch
# databases of an empty PostGIS server.
#
#   1. The runner applies every file to an empty database, and a second run applies 0.
#   2. --verify-idempotent: each file twice in a row, then all of them again in order,
#      then each alone on the finished schema. Nothing may fail or change the database.
#   3. The schema from (2) is the schema from (1).
#   4. Two runs started together apply each file once (the advisory lock).
#   5. A failing file is rolled back without a ledger row, and later files do not run.
#   6. An applied file that has since changed stops the run before anything is applied.
#
# The SQL test suite (scripts/run-backend-tests.sh) runs after this, separately.
#
# Usage: PGHOST=localhost PGUSER=postgres scripts/check-migrations.sh
# Needs psql, pg_dump and a superuser, like run-backend-tests.sh.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
MIGRATIONS_DIR="$REPO_ROOT/backend/migrations"
RUNNER="$SCRIPT_DIR/apply-migrations.sh"

export PGHOST="${PGHOST:-/var/run/postgresql}"
export PGPORT="${PGPORT:-5432}"
export PGUSER="${PGUSER:-postgres}"
unset DATABASE_URL PGDATABASE
# backend/init gives the authenticator role this password. Nothing here logs in with it.
export POSTGRES_PASSWORD="${POSTGRES_PASSWORD:-$(openssl rand -hex 16)}"

PREFIX="${TEST_DB:-lociate_test}_mig"
DBS=("${PREFIX}_apply" "${PREFIX}_verify" "${PREFIX}_race")
WORK="$(mktemp -d)"

admin() { psql --dbname=postgres --no-psqlrc --quiet -v ON_ERROR_STOP=1 "$@"; }
in_db() { local db="$1"; shift; psql --dbname="$db" --no-psqlrc --quiet -v ON_ERROR_STOP=1 -tA "$@"; }
fail() { echo "FAILED: $*" >&2; exit 1; }

cleanup() {
    for db in "${DBS[@]}"; do admin -c "DROP DATABASE IF EXISTS $db WITH (FORCE)" >/dev/null 2>&1 || true; done
    rm -rf "$WORK"
}
trap cleanup EXIT

# What production has before `migrate` runs: backend/init, then the tables GoTrue and
# storage-api create (the stand-ins in 00_bootstrap.sql, without the test helpers).
scratch() {
    admin -c "DROP DATABASE IF EXISTS $1 WITH (FORCE)" >/dev/null
    admin -c "CREATE DATABASE $1" >/dev/null
    for init in "$REPO_ROOT"/backend/init/*.sql; do
        in_db "$1" -f "$init" >/dev/null 2>&1 || fail "backend/init on $1: $init"
    done
    sed '/^-- Assertion helpers/,$d' "$REPO_ROOT/backend/tests/00_bootstrap.sql" | in_db "$1" -f - >/dev/null
}

schema() { pg_dump --dbname="$1" --schema-only | grep -Ev '^\\(un)?restrict '; }

total=$(find "$MIGRATIONS_DIR" -maxdepth 1 -name '[0-9]*.sql' | wc -l | tr -d ' ')
echo "==> $total migrations in backend/migrations"

# ---------------------------------------------------------------------------
echo "==> 1. Apply to an empty database, then apply again"
A="${DBS[0]}"
scratch "$A"
PGDATABASE="$A" bash "$RUNNER" --dry-run | tail -n 1
first="$(PGDATABASE="$A" bash "$RUNNER")" || { echo "$first"; fail "the first run"; }
echo "$first" | tail -n 1
[ "$(echo "$first" | tail -n 1)" = "Applied $total migration(s); $total of $total applied, 0 pending." ] \
    || fail "the first run did not apply all $total"
again="$(PGDATABASE="$A" bash "$RUNNER")"
echo "$again"
[ "$again" = "Up to date: $total migrations applied, 0 pending." ] || fail "the second run applied something"
dry="$(PGDATABASE="$A" bash "$RUNNER" --dry-run)"
[ "$dry" = "Up to date: $total migrations applied, 0 pending." ] || fail "--dry-run still lists something: $dry"
status_line="$(PGDATABASE="$A" bash "$RUNNER" --status | tail -n 1)"
[ "$status_line" = "$total migrations: $total applied, 0 pending, 0 changed." ] || fail "--status says $status_line"
[ "$(in_db "$A" -c "SELECT count(*) FROM public.schema_migrations")" = "$total" ] || fail "ledger row count"
echo "ok: applied $total, then 0; the ledger has $total rows"

# ---------------------------------------------------------------------------
echo "==> 2. Every file run a second time (--verify-idempotent)"
V="${DBS[1]}"
scratch "$V"
PGDATABASE="$V" bash "$RUNNER" --verify-idempotent || fail "--verify-idempotent"
after="$(PGDATABASE="$V" bash "$RUNNER")"
[ "$after" = "Up to date: $total migrations applied, 0 pending." ] || fail "after verifying, the runner still had work: $after"

# ---------------------------------------------------------------------------
echo "==> 3. Running each file twice ends at the same schema as running it once"
if ! diff -u <(schema "$A") <(schema "$V") >"$WORK/schema.diff"; then
    head -n 60 "$WORK/schema.diff" >&2
    fail "the schemas differ"
fi
echo "ok: identical schemas"

# ---------------------------------------------------------------------------
echo "==> 4. Two runs at once"
R="${DBS[2]}"
scratch "$R"
PGDATABASE="$R" bash "$RUNNER" >"$WORK/race1" 2>&1 & p1=$!
PGDATABASE="$R" bash "$RUNNER" >"$WORK/race2" 2>&1 & p2=$!
s1=0; s2=0
wait "$p1" || s1=$?
wait "$p2" || s2=$?
if [ "$s1" -ne 0 ] || [ "$s2" -ne 0 ]; then
    cat "$WORK/race1" "$WORK/race2" >&2
    fail "a concurrent run failed"
fi
[ "$(in_db "$R" -c "SELECT count(*) FROM public.schema_migrations")" = "$total" ] || fail "ledger rows after the race"
applied_lines=$(cat "$WORK/race1" "$WORK/race2" | grep -c ' \.\.\. ok$' || true)
[ "$applied_lines" -eq "$total" ] || fail "the two runs applied $applied_lines files between them, not $total"
echo "ok: $total files applied once between the two runs"

# ---------------------------------------------------------------------------
echo "==> 5. A failing migration stops the run and leaves no trace"
mkdir "$WORK/failing"
cp "$MIGRATIONS_DIR"/[0-9]*.sql "$WORK/failing/"
printf 'CREATE TABLE public.migration_check_ok (id INT);\n' >"$WORK/failing/900_ok.sql"
printf 'CREATE TABLE public.migration_check_half (id INT);\nSELECT 1 / 0;\n' >"$WORK/failing/901_fails.sql"
printf 'CREATE TABLE public.migration_check_never (id INT);\n' >"$WORK/failing/902_after.sql"
if MIGRATIONS_DIR="$WORK/failing" PGDATABASE="$A" bash "$RUNNER" >"$WORK/failing.out" 2>&1; then
    cat "$WORK/failing.out" >&2
    fail "the runner succeeded with a failing migration"
fi
grep -q 'FAILED on 901_fails.sql' "$WORK/failing.out" || { cat "$WORK/failing.out" >&2; fail "the failure was not named"; }
got="$(in_db "$A" -c "SELECT string_agg(filename, ',' ORDER BY filename) FROM public.schema_migrations WHERE filename >= '900'")"
[ "$got" = "900_ok.sql" ] || fail "ledger after the failure: $got"
got="$(in_db "$A" -c "SELECT concat_ws(',', to_regclass('public.migration_check_ok'),
    to_regclass('public.migration_check_half'), to_regclass('public.migration_check_never'))")"
[ "$got" = "migration_check_ok" ] || fail "tables after the failure: $got"
echo "ok: the file before it is applied, the failing one is rolled back, the one after never ran"

# ---------------------------------------------------------------------------
echo "==> 6. An applied migration that changed stops the run"
printf '\n-- edited after it was applied\n' >>"$WORK/failing/001_create_users.sql"
printf 'CREATE TABLE public.migration_check_half (id INT);\n' >"$WORK/failing/901_fails.sql"
if MIGRATIONS_DIR="$WORK/failing" PGDATABASE="$A" bash "$RUNNER" >"$WORK/drift.out" 2>&1; then
    cat "$WORK/drift.out" >&2
    fail "the runner applied migrations although 001 changed"
fi
grep -q -- '- 001_create_users.sql' "$WORK/drift.out" || { cat "$WORK/drift.out" >&2; fail "the changed file was not named"; }
[ -z "$(in_db "$A" -c "SELECT to_regclass('public.migration_check_half')")" ] || fail "something was applied after the drift"
echo "ok: refused, nothing applied"

echo "==> Migrations and runner checks passed"
