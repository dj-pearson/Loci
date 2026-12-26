#!/bin/bash
# run-backend-tests.sh — applies the migrations to a scratch database and runs the
# SQL test suite in backend/tests/ (US-207).
#
# Usage:
#   scripts/run-backend-tests.sh                 # uses PG* env vars / local socket
#   PGHOST=localhost PGPORT=5432 PGUSER=postgres scripts/run-backend-tests.sh
#
# Requires a PostgreSQL 15+ server and client with PostGIS, a superuser, GNU tar and age.
# In CI this is a postgis/postgis service container. The scratch database is
# dropped and recreated on every run so results never depend on prior state.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
MIGRATIONS_DIR="$REPO_ROOT/backend/migrations"
TESTS_DIR="$REPO_ROOT/backend/tests"

TEST_DB="${TEST_DB:-lociate_test}"
export PGHOST="${PGHOST:-/var/run/postgresql}"
export PGPORT="${PGPORT:-5432}"
export PGUSER="${PGUSER:-postgres}"

psql_admin() { psql --dbname=postgres --no-psqlrc --quiet -v ON_ERROR_STOP=1 "$@"; }
psql_test() { psql --dbname="$TEST_DB" --no-psqlrc -v ON_ERROR_STOP=1 "$@"; }

echo "==> Recreating scratch database '$TEST_DB'"
psql_admin -c "DROP DATABASE IF EXISTS $TEST_DB WITH (FORCE);" >/dev/null
psql_admin -c "CREATE DATABASE $TEST_DB;" >/dev/null

# init/ gives the authenticator role this password. Nothing here logs in with it.
export POSTGRES_PASSWORD="${POSTGRES_PASSWORD:-$(openssl rand -hex 16)}"

echo "==> Running backend/init, then standing in for GoTrue and storage-api"
for init in "$REPO_ROOT"/backend/init/*.sql; do
    psql_test --quiet -f "$init" >/dev/null
done
psql_test --quiet -f "$TESTS_DIR/00_bootstrap.sql" >/dev/null

echo "==> Applying migrations"
for migration in "$MIGRATIONS_DIR"/[0-9]*.sql; do
    name="$(basename "$migration")"
    printf '    %s\n' "$name"
    # One transaction per file, as apply-migrations.sh does it.
    if ! psql_test --quiet --single-transaction -f "$migration" >/dev/null; then
        echo "FAILED applying $name" >&2
        exit 1
    fi
done

echo "==> Running tests"
status=0
for test_file in "$TESTS_DIR"/[1-9]*.sql; do
    name="$(basename "$test_file")"
    echo "--- $name"
    # Assertions raise, and ON_ERROR_STOP turns that into a non-zero exit.
    if psql_test -f "$test_file" 2>&1 | sed 's/^/    /'; then
        echo "    PASS $name"
    else
        echo "    FAIL $name" >&2
        status=1
    fi
done

# Scripts for what one session cannot show, such as two requests racing. They
# commit, so they run after the SQL files, which roll back.
for test_script in "$TESTS_DIR"/[1-9]*.sh; do
    name="$(basename "$test_script")"
    echo "--- $name"
    if TEST_DB="$TEST_DB" bash "$test_script" 2>&1 | sed 's/^/    /'; then
        echo "    PASS $name"
    else
        echo "    FAIL $name" >&2
        status=1
    fi
done

if [ "$status" -eq 0 ]; then
    echo "==> All backend tests passed"
else
    echo "==> Backend tests FAILED" >&2
fi
exit "$status"
