#!/bin/bash
# US-231 to US-239: 012 onward has to apply to a database that already holds rows
# written under the old rules, and has to repair them. The main suite migrates an
# empty database, which exercises none of the backfills.
set -euo pipefail

TESTS_DIR="$(cd "$(dirname "$0")" && pwd)"
MIGRATIONS_DIR="$TESTS_DIR/../migrations"
UPGRADE_DB="${TEST_DB}_upgrade"

admin() { psql --dbname=postgres --no-psqlrc --quiet -v ON_ERROR_STOP=1 "$@"; }
db() { psql --dbname="$UPGRADE_DB" --no-psqlrc --quiet -v ON_ERROR_STOP=1 "$@"; }
migrate() {
    for f in "$MIGRATIONS_DIR"/0*.sql; do
        n="$(basename "$f" | cut -c1-3)"
        if [ "$((10#$n))" -ge "$1" ] && [ "$((10#$n))" -le "$2" ]; then
            db --single-transaction -f "$f" >/dev/null
        fi
    done
}

admin -c "DROP DATABASE IF EXISTS $UPGRADE_DB WITH (FORCE)"
admin -c "CREATE DATABASE $UPGRADE_DB"
trap 'admin -c "DROP DATABASE IF EXISTS $UPGRADE_DB WITH (FORCE)"' EXIT

for init in "$TESTS_DIR/../init"/*.sql; do db -f "$init" >/dev/null; done
db -f "$TESTS_DIR/00_bootstrap.sql" >/dev/null
migrate 1 11

db <<'SQL'
INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
    ('aaaaaaaa-0000-0000-0000-000000000091', 'ann@example.com', '{"display_name": "Ann"}'),
    ('aaaaaaaa-0000-0000-0000-000000000092', 'ben@example.com', '{}'),
    ('aaaaaaaa-0000-0000-0000-000000000093', 'cat@example.com', '{"full_name": "Cat"}');
UPDATE public.users SET subscription_tier = 'Family' WHERE display_name = 'ann@example.com';
UPDATE public.users SET subscription_tier = 'gold' WHERE display_name = 'ben@example.com';
-- A phone handed from Ann to Ben: both rows name it.
UPDATE public.users SET apns_token = 'phone', updated_at = '2026-01-01' WHERE display_name = 'ann@example.com';
UPDATE public.users SET apns_token = 'phone', fcm_token = 'pixel', updated_at = '2026-02-01'
WHERE display_name = 'ben@example.com';

INSERT INTO public.households (id, name, owner_id, invite_code, invite_expires_at)
SELECT 'dddddddd-0000-0000-0000-000000000091', '  ' || repeat('h', 60), id, 'UPGR42', '2099-01-01'
FROM public.users WHERE display_name = 'ann@example.com';
INSERT INTO public.household_members (household_id, user_id, display_name, role)
SELECT 'dddddddd-0000-0000-0000-000000000091', id, display_name, 'owner'
FROM public.users WHERE display_name <> 'Cat';

INSERT INTO public.loci (id, user_id, household_id, location, transcription, category,
                         is_shared, created_by_name, updated_at)
SELECT ('eeeeeeee-0000-0000-0000-00000000009' || v.n)::uuid, u.id, v.home::uuid,
       'SRID=4326;POINT(-122 37)', v.body, v.category, v.shared, v.author, v.at::timestamptz
FROM (VALUES
    (1, 'ann@example.com', 'dddddddd-0000-0000-0000-000000000091', 'ok', 'FOOD', true, 'ann@example.com', '2099-01-01'),
    (2, 'ben@example.com', NULL, 'orphan share', 'nonsense', true, NULL, '2026-01-01'),
    (3, 'Cat', 'dddddddd-0000-0000-0000-000000000091', 'not a member', 'general', true, 'Mom', '2026-01-01'),
    (4, 'Cat', NULL, 'summary text', 'general', false, 'AI Summary', '2026-01-01')
) v (n, who, home, body, category, shared, author, at)
JOIN public.users u ON u.display_name = v.who;
SQL

migrate 12 999

check_upgraded() {
db >/dev/null <<'SQL'
SELECT tests.assert_equals(
    (SELECT string_agg(display_name || ':' || subscription_tier, ',' ORDER BY auth_id) FROM public.users),
    'Ann:family,User:free,Cat:free', 'names and tiers are repaired');
SELECT tests.assert_equals(
    (SELECT count(*)::int FROM public.users u JOIN auth.users a ON a.id = u.auth_id
     WHERE lower(u.display_name) = lower(a.email)), 0, 'no display name is an email');
SELECT tests.assert_equals(
    (SELECT string_agg(display_name || ':' || role, ',' ORDER BY display_name) FROM public.household_members),
    'Ann:owner,User:member', 'members get the repaired name and their real role');
SELECT tests.assert_equals((SELECT name FROM public.households), repeat('h', 50), 'long names are cut');
SELECT tests.assert_equals(
    (SELECT code || ':' || expires_at::date FROM public.household_invites
     WHERE household_id = 'dddddddd-0000-0000-0000-000000000091'),
    'UPGR42:2099-01-01', 'invite codes move to their own table');
SELECT tests.assert_equals(
    (SELECT string_agg(concat_ws(':', right(id::text, 1), category, is_shared, household_id IS NOT NULL,
        created_by_name, deleted_at IS NOT NULL, transcription, latitude, longitude), ' ' ORDER BY id)
     FROM public.loci),
    '1:food:t:t:Ann:f:ok:37:-122 2:general:f:f:User:f:orphan share:37:-122 '
        '3:general:f:f:Cat:f:not a member:37:-122 4:general:f:f:Cat:t::37:-122',
    'loci are normalized, wrongly shared notes are private, the generated summary is retired');
SELECT tests.assert_equals(
    (SELECT string_agg(u.display_name || ':' || p.platform || ':' || p.token, ',' ORDER BY p.token)
     FROM public.push_devices p JOIN public.users u ON u.id = p.user_id),
    'User:ios:phone,User:android:pixel', 'registered phones move to their own table, once each');
SELECT tests.assert_equals((SELECT max(updated_at) <= clock_timestamp() FROM public.loci), true,
    'no cursor value is in the future');
SQL
}
check_upgraded
echo "ok: 012 onward upgrades a populated database"

# Every migration is idempotent: running them all again, in order, on the upgraded rows
# must neither fail nor change one of them. The one-time moves (013's backfill, 018's
# token copy, 021's invite codes) are the ones that could.
rows() {
    pg_dump --dbname="$UPGRADE_DB" --data-only | grep -Ev '^\\(un)?restrict ' | LC_ALL=C sort
}
before="$(rows)"
migrate 1 999
check_upgraded
if [ "$(rows)" != "$before" ]; then
    diff <(printf '%s\n' "$before") <(rows) | head -n 40 >&2
    echo "ASSERTION FAILED: running every migration again changed the upgraded rows" >&2
    exit 1
fi
echo "ok: running every migration again leaves the upgraded rows as they were"
