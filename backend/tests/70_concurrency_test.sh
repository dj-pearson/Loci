#!/bin/bash
# US-235, US-238: rules that only matter when two requests arrive together.
# Uses TEST_DB and the PG* variables from scripts/run-backend-tests.sh.
set -euo pipefail

db() { psql --dbname="$TEST_DB" --no-psqlrc --quiet -v ON_ERROR_STOP=1 -tA "$@"; }

expect() {
    if [ "$1" != "$2" ]; then
        echo "ASSERTION FAILED: $3: expected '$2', got '$1'" >&2
        exit 1
    fi
    echo "ok: $3"
}

# ---- Ten people accept one invite to a household that has five members --------
db >/dev/null <<'SQL'
DO $$
DECLARE
    owner UUID := tests.make_user('RaceOwner', 'family');
    home UUID;
    i INT;
BEGIN
    INSERT INTO public.households (name, owner_id) VALUES ('Race', owner) RETURNING id INTO home;
    INSERT INTO public.household_invites (household_id, code, expires_at)
    VALUES (home, 'RACE22', now() + interval '1 hour');
    INSERT INTO public.household_members (household_id, user_id, display_name, role)
    VALUES (home, owner, 'RaceOwner', 'owner');
    FOR i IN 1..4 LOOP
        PERFORM public.accept_household_invite('RACE22', tests.make_user('RaceIn' || i));
    END LOOP;
    FOR i IN 1..10 LOOP PERFORM tests.make_user('RaceTry' || i); END LOOP;
END
$$;
SQL

out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
pids=()
for i in $(seq 1 10); do
    # pg_sleep after the call holds the transaction open so the others overlap it.
    db -c "SELECT public.accept_household_invite('RACE22', (SELECT id FROM public.users WHERE display_name = 'RaceTry$i'))->>'status' FROM (SELECT 1) x" \
       -c "SELECT pg_sleep(0.05)" --single-transaction >"$out/accept$i" &
    pids+=($!)
done
for pid in "${pids[@]}"; do wait "$pid"; done

expect "$(cat "$out"/accept* | grep -c '^ok$')" 1 "ten parallel accepts with one place left let one in"
expect "$(cat "$out"/accept* | grep -c '^full$')" 9 "the other nine are told it is full"
expect "$(db -c "SELECT count(*) FROM public.household_members hm JOIN public.household_invites i ON i.household_id = hm.household_id WHERE i.code = 'RACE22'")" \
    6 "the household has six members"

# ---- Two inserts by a free user with nine active notes -------------------------
db -c "SELECT tests.make_user('RaceFree')" >/dev/null
insert="INSERT INTO public.loci (user_id, location) SELECT id, 'SRID=4326;POINT(1 1)' FROM public.users WHERE display_name = 'RaceFree'"
for _ in $(seq 1 9); do db -c "$insert"; done

pids=()
for i in 1 2; do
    db --single-transaction -c "$insert" -c "SELECT pg_sleep(0.3)" >/dev/null 2>"$out/insert$i" &
    pids+=($!)
done
failed=0
for pid in "${pids[@]}"; do wait "$pid" || failed=$((failed + 1)); done

expect "$failed" 1 "one of two concurrent inserts at nine is refused"
expect "$(cat "$out"/insert* | grep -c 'HINT:  tier_limit')" 1 "with the tier_limit hint"
expect "$(db -c "SELECT count(*) FROM public.loci l JOIN public.users u ON u.id = l.user_id WHERE u.display_name = 'RaceFree'")" \
    10 "leaving exactly ten"
