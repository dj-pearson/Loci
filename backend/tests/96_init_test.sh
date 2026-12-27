#!/bin/bash
# US-248: backend/init is all the preparation a plain PostGIS database needs, and
# apply-migrations.sh, the way the `migrate` service runs it, does the rest.
set -euo pipefail

TESTS_DIR="$(cd "$(dirname "$0")" && pwd)"
BARE_DB="${TEST_DB}_bare"
MIGRATE="$TESTS_DIR/../../scripts/apply-migrations.sh"

admin() { psql --dbname=postgres --no-psqlrc --quiet -v ON_ERROR_STOP=1 "$@"; }
db() { psql --dbname="$BARE_DB" --no-psqlrc --quiet -v ON_ERROR_STOP=1 -tA "$@"; }
fail() { echo "ASSERTION FAILED: $*" >&2; exit 1; }

admin -c "DROP DATABASE IF EXISTS $BARE_DB WITH (FORCE)"
admin -c "CREATE DATABASE $BARE_DB TEMPLATE template0"
trap 'admin -c "DROP DATABASE IF EXISTS $BARE_DB WITH (FORCE)"' EXIT

for run in first second; do
    for init in "$TESTS_DIR/../init"/*.sql; do db -f "$init" >/dev/null 2>&1 || fail "$run run of $init"; done
done
echo "ok: init applies to a bare database, twice"

# What GoTrue and storage-api add when they start: tables, and no grants.
sed '/^-- Assertion helpers/,$d' "$TESTS_DIR/00_bootstrap.sql" | db -f - >/dev/null

PGDATABASE="$BARE_DB" bash "$MIGRATE" | tail -n 1
again="$(PGDATABASE="$BARE_DB" bash "$MIGRATE" 2>/dev/null)"
[[ "$again" == "Up to date"* ]] || fail "a second run applied something: $again"
echo "ok: a second run has nothing to do"

got="$(db -c "SELECT rolcanlogin, rolinherit, rolsuper, rolbypassrls,
    pg_has_role(oid, 'anon', 'MEMBER'), pg_has_role(oid, 'authenticated', 'MEMBER'),
    pg_has_role(oid, 'service_role', 'MEMBER') FROM pg_roles WHERE rolname = 'authenticator'")"
[ "$got" = "t|f|f|f|t|t|t" ] || fail "authenticator is $got"
echo "ok: authenticator can only log in and switch role"

got="$(db -c "SELECT has_table_privilege('authenticated', 'storage.objects', 'INSERT'),
    has_table_privilege('service_role', 'storage.buckets', 'SELECT'),
    has_table_privilege('anon', 'storage.objects', 'SELECT'),
    has_table_privilege('authenticated', 'auth.users', 'SELECT'),
    has_function_privilege('authenticated', 'auth.uid()', 'EXECUTE')")"
[ "$got" = "t|t|f|f|t" ] || fail "storage and auth privileges are $got"
echo "ok: signed-in users reach storage objects and never auth.users"

got="$(db -c "SELECT string_agg(tablename, ',') FROM pg_tables
    WHERE schemaname = 'public' AND NOT rowsecurity AND tablename <> 'spatial_ref_sys'")"
[ -z "$got" ] || fail "no row security on $got"
echo "ok: every table has row security, the migration ledger included"
