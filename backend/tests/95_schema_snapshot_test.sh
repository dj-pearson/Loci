#!/bin/bash
# US-247: edge-functions/contract/schema.json describes this schema. The contract test
# in edge-functions checks the apps and the sidecar against that file without needing a
# database, so the file has to be right.
#
# After a migration that changes the API surface, rewrite it with:
#   UPDATE_SNAPSHOT=1 scripts/run-backend-tests.sh
set -euo pipefail

SNAPSHOT="$(cd "$(dirname "$0")/../.." && pwd)/edge-functions/contract/schema.json"
db() { psql --dbname="$TEST_DB" --no-psqlrc --quiet -v ON_ERROR_STOP=1 -tA; }

current="$(db <<'SQL'
WITH rel AS (
    SELECT c.oid, c.relname FROM pg_class c
    WHERE c.relnamespace = 'public'::regnamespace AND c.relkind IN ('r', 'v')
      -- PostGIS brings its own tables.
      AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.objid = c.oid AND d.deptype = 'e')
), fn AS (
    SELECT p.oid, p.proname, p.proargnames[1:p.pronargs] AS args FROM pg_proc p
    WHERE p.pronamespace = 'public'::regnamespace
      AND p.prorettype <> 'trigger'::regtype
      AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.objid = p.oid AND d.deptype = 'e')
)
SELECT jsonb_pretty(jsonb_build_object(
    'tables', (SELECT jsonb_object_agg(rel.relname, jsonb_build_object(
        -- A function that takes one row of the table is a column to PostgREST (021).
        'columns', (SELECT jsonb_agg(col ORDER BY col) FROM (
                        SELECT a.attname::text AS col FROM pg_attribute a
                        WHERE a.attrelid = rel.oid AND a.attnum > 0 AND NOT a.attisdropped
                        UNION
                        SELECT p.proname::text FROM pg_proc p JOIN pg_class t ON t.oid = rel.oid
                        WHERE p.pronamespace = 'public'::regnamespace AND p.pronargs = 1
                          AND p.proargtypes[0] = t.reltype) cols),
        'client', jsonb_build_object(
            'select', has_any_column_privilege('authenticated', rel.oid, 'SELECT'),
            'insert', has_any_column_privilege('authenticated', rel.oid, 'INSERT'),
            'update', has_any_column_privilege('authenticated', rel.oid, 'UPDATE'),
            'delete', has_table_privilege('authenticated', rel.oid, 'DELETE'))
    )) FROM rel),
    'functions', (SELECT jsonb_object_agg(fn.proname, jsonb_build_object(
        'args', COALESCE(to_jsonb(fn.args), '[]'),
        'client', has_function_privilege('authenticated', fn.oid, 'EXECUTE')
    )) FROM fn),
    'buckets', (SELECT jsonb_agg(id ORDER BY id) FROM storage.buckets)
));
SQL
)"

if [ "${UPDATE_SNAPSHOT:-}" = 1 ]; then
    printf '%s\n' "$current" >"$SNAPSHOT"
    echo "wrote $SNAPSHOT"
elif ! diff -u "$SNAPSHOT" <(printf '%s\n' "$current"); then
    echo "ASSERTION FAILED: contract/schema.json is out of date; see the top of this file" >&2
    exit 1
else
    echo "ok: contract/schema.json matches the migrated schema"
fi

unindexed="$(db <<'SQL'
SELECT c.conrelid::regclass || '.' || a.attname
FROM pg_constraint c JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = c.conkey[1]
WHERE c.contype = 'f' AND c.connamespace = 'public'::regnamespace
  AND NOT EXISTS (SELECT 1 FROM pg_index i WHERE i.indrelid = c.conrelid AND i.indkey[0] = c.conkey[1])
SQL
)"
if [ -n "$unindexed" ]; then
    echo "ASSERTION FAILED: foreign keys without an index: $unindexed" >&2
    exit 1
fi
echo "ok: every foreign key in public has an index"
