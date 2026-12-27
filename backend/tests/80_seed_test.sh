#!/bin/bash
# US-248: backend/seed.sql applies to a migrated database and can be run again.
set -euo pipefail

SEED="$(cd "$(dirname "$0")/.." && pwd)/seed.sql"
db() { psql --dbname="$TEST_DB" --no-psqlrc --quiet -v ON_ERROR_STOP=1 -tA "$@"; }
counts() {
    db -c "SELECT count(DISTINCT u.id), count(DISTINCT hm.id), count(DISTINCT l.id)
           FROM public.users u
           JOIN auth.users a ON a.id = u.auth_id
           LEFT JOIN public.household_members hm ON hm.user_id = u.id
           LEFT JOIN public.loci l ON l.user_id = u.id
           WHERE a.email IN ('alice@example.com', 'bob@example.com')"
}

for run in first second; do
    db -f "$SEED"
    got="$(counts)"
    if [ "$got" != "2|2|10" ]; then
        echo "ASSERTION FAILED: $run seed run: expected 2|2|10 users|members|loci, got $got" >&2
        exit 1
    fi
    echo "ok: $run seed run leaves 2 users, 2 members and 10 loci"
done
