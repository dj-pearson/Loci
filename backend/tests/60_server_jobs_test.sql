-- US-241, US-245, US-249: subscription events, digest selection and sign-in lockout.

\set ON_ERROR_STOP on
BEGIN;

SELECT tests.make_user('Ann'), tests.make_user('Ben');
CREATE TEMP TABLE ids AS SELECT id AS user_id, auth_id, display_name AS who FROM public.users;
GRANT SELECT ON ids TO service_role;
SELECT tests.assert_equals((SELECT count(*)::int FROM ids), 2, 'fixtures exist');

SET ROLE service_role;

DO $$
DECLARE
    ann UUID := (SELECT auth_id FROM ids WHERE who = 'Ann');
    ben UUID := (SELECT auth_id FROM ids WHERE who = 'Ben');
    t0 BIGINT := (extract(epoch FROM now()) * 1000)::bigint;

    tier_query CONSTANT TEXT := 'SELECT subscription_tier FROM public.users WHERE auth_id = $1';
    tier TEXT;
BEGIN
    RAISE NOTICE 'revenuecat: ordering and idempotency';
    PERFORM tests.assert_equals(
        public.apply_revenuecat_event('e1', 'INITIAL_PURCHASE', ARRAY[ann], 'premium', t0 - 3600000)->>'status',
        'applied', 'an hour-old first delivery is applied');
    PERFORM tests.assert_equals(
        public.apply_revenuecat_event('e1', 'INITIAL_PURCHASE', ARRAY[ann], 'family', t0)->>'status',
        'duplicate', 'the same event id changes state once');
    PERFORM tests.assert_equals(
        public.apply_revenuecat_event('e2', 'RENEWAL', ARRAY[ann], 'family', t0)->>'status',
        'applied', 'a newer event applies');
    PERFORM tests.assert_equals(
        public.apply_revenuecat_event('e3', 'EXPIRATION', ARRAY[ann], 'free', t0 - 1000)->>'status',
        'stale', 'an older event does not');
    EXECUTE tier_query INTO tier USING ann;
    PERFORM tests.assert_equals(tier, 'family', 'so the renewal stands');
    PERFORM tests.assert_equals(
        public.apply_revenuecat_event('e4', 'RENEWAL', ARRAY[gen_random_uuid()], 'family', t0)->>'status',
        'unmatched', 'an unknown customer is reported');
    PERFORM tests.assert_equals(
        public.apply_revenuecat_event('e4', 'RENEWAL', ARRAY[gen_random_uuid(), ben], 'premium', t0)->>'status',
        'applied', 'an unmatched event is not recorded, and aliases are tried');
    PERFORM tests.assert_error(
        format('SELECT public.apply_revenuecat_event(%L, %L, ARRAY[%L]::uuid[], %L, %s)', 'e5', 'X', ann, 'gold', t0),
        '22023', 'an unknown tier is refused');

    PERFORM tests.assert_equals(
        public.apply_revenuecat_transfer('t1', ARRAY[ann], ARRAY[ben], t0 + 1000)->>'status',
        'applied', 'a transfer applies');
    EXECUTE tier_query INTO tier USING ann;
    PERFORM tests.assert_equals(tier, 'free', 'the source loses the plan');
    EXECUTE tier_query INTO tier USING ben;
    PERFORM tests.assert_equals(tier, 'family', 'the target gains it');
    PERFORM tests.assert_equals(
        public.apply_revenuecat_transfer('t1', ARRAY[ben], ARRAY[ann], t0 + 2000)->>'status',
        'duplicate', 'a repeated transfer does nothing');
    PERFORM tests.assert_equals(
        public.apply_revenuecat_transfer('t2', ARRAY[ben], ARRAY[gen_random_uuid()], t0 + 3000)->>'status',
        'applied', 'a transfer to an unknown customer still applies to the source');
    EXECUTE tier_query INTO tier USING ben;
    PERFORM tests.assert_equals(tier, 'free', 'the source loses the plan either way');
    PERFORM tests.assert_equals(
        public.apply_revenuecat_transfer('t3', ARRAY[gen_random_uuid()], ARRAY[gen_random_uuid()], t0)->>'status',
        'unmatched', 'a transfer between unknown customers is reported');

    RAISE NOTICE 'revenuecat: a looked-up plan';
    PERFORM tests.assert_equals(public.sync_subscription_tier(ann, 'family', now() + interval '1 hour'),
        'family', 'a newer answer is stored');
    PERFORM tests.assert_equals(public.sync_subscription_tier(ann, 'free', now() + interval '59 minutes'),
        'family', 'an answer older than the last change is not, and the stored plan comes back');
    PERFORM tests.assert_equals(public.sync_subscription_tier(ann, 'family', now() + interval '3 hours'),
        'family', 'the same plan again');
    PERFORM tests.assert_equals(
        public.apply_revenuecat_event('l1', 'RENEWAL', ARRAY[ann], 'premium', t0 + 7200000)->>'status',
        'applied', 'which does not make a later event look old');
    PERFORM tests.assert_equals(
        public.sync_subscription_tier(gen_random_uuid(), 'premium', now()), NULL::text, 'no profile');
    PERFORM tests.assert_error(
        format('SELECT public.sync_subscription_tier(%L, %L, now())', ann, 'gold'),
        '22023', 'an unknown tier is refused here too');
END
$$;

RESET ROLE;

-- ---- Digest ----------------------------------------------------------------

-- 2026-07-05 is a Sunday; Chicago is UTC-5 in July.
CREATE TEMP TABLE digest_ids AS
SELECT tests.make_user('Chi', 'premium') AS chi, tests.make_user('Utc') AS utc,
       tests.make_user('Bad', 'family') AS bad, tests.make_user('Off', 'premium') AS opted_out,
       tests.make_user('Idle', 'premium') AS idle, tests.make_user('Bare', 'premium') AS tokenless,
       tests.make_user('Lapsed') AS lapsed;
-- Utc is on the free plan but belongs to a household, so their notes sync too.
WITH h AS (INSERT INTO public.households (name, owner_id, invite_code)
           SELECT 'Digest', bad, 'DIGEST' FROM digest_ids RETURNING id)
INSERT INTO public.household_members (household_id, user_id, display_name, role)
SELECT h.id, m.id, m.name, m.role FROM h, digest_ids d,
    LATERAL (VALUES (d.bad, 'Bad', 'owner'), (d.utc, 'Utc', 'member')) m (id, name, role);
GRANT SELECT ON digest_ids TO service_role;
UPDATE public.users u SET apns_token = 'tok-' || u.id, timezone = v.tz, digest_enabled = v.enabled
FROM digest_ids d, LATERAL (VALUES
    (d.chi, 'America/Chicago', true), (d.utc, NULL, true), (d.bad, 'Mars/Base', true),
    (d.opted_out, NULL, false), (d.idle, NULL, true), (d.lapsed, NULL, true)) v (id, tz, enabled)
WHERE u.id = v.id;
INSERT INTO public.loci (user_id, location, location_name, created_at, is_archived)
SELECT v.id, 'SRID=4326;POINT(1 1)', v.place, v.at::timestamptz, v.archived
FROM digest_ids d, LATERAL (VALUES
    (d.chi, 'Cafe', '2026-07-04', false), (d.chi, 'Cafe', '2026-06-20', false),
    (d.chi, 'Park', '2026-07-03', false), (d.chi, 'Gym', '2026-06-01', true),
    (d.utc, NULL, '2026-07-01', false), (d.bad, NULL, '2026-07-01', false),
    (d.opted_out, NULL, '2026-07-01', false), (d.idle, NULL, '2026-05-01', false),
    (d.tokenless, NULL, '2026-07-01', false), (d.lapsed, NULL, '2026-07-01', false)) v (id, place, at, archived);

SET ROLE service_role;
DO $$
DECLARE
    d digest_ids;
BEGIN
    RAISE NOTICE 'digest: who is due';
    SELECT * INTO d FROM digest_ids;
    PERFORM tests.assert_equals(
        (SELECT array_agg(user_id ORDER BY user_id) FROM public.weekly_digest_batch('2026-07-05 10:00Z')),
        (SELECT array_agg(x ORDER BY x) FROM unnest(ARRAY[d.utc, d.bad]) x),
        'at 10:00 UTC: users without a usable zone; not the opted-out, idle, tokenless or lapsed');
    PERFORM tests.assert_equals(
        (SELECT row(user_id, weekly_count, total_count, top_location)::text
         FROM public.weekly_digest_batch('2026-07-05 15:00Z')),
        row(d.chi, 2, 3, 'Cafe')::text, 'at 10:00 in Chicago: only Chicago, with its counts');
    PERFORM tests.assert_equals(
        (SELECT devices FROM public.weekly_digest_batch('2026-07-05 15:00Z')),
        jsonb_build_array(jsonb_build_object('platform', 'ios', 'token', 'tok-' || d.chi)),
        'with the phones to send to');
    PERFORM tests.assert_equals(
        (SELECT count(*)::int FROM public.weekly_digest_batch('2026-07-05 14:00Z')
         WHERE user_id = d.chi), 0, 'not at 09:00 in Chicago');
    PERFORM tests.assert_equals(
        (SELECT count(*)::int FROM public.weekly_digest_batch('2026-07-06 15:00Z')), 0,
        'not on a Monday');
    PERFORM tests.assert_equals(
        (WITH p1 AS (SELECT user_id FROM public.weekly_digest_batch('2026-07-06 15:00Z', NULL, 2, true)),
              last AS (SELECT user_id FROM p1 ORDER BY user_id DESC LIMIT 1)
         SELECT (SELECT count(*) FROM p1)::int * 10 + count(*)::int
         FROM last, public.weekly_digest_batch('2026-07-06 15:00Z', last.user_id, 2, true)),
        21, 'paging covers all three without repeats');
END
$$;

-- ---- Lockout ---------------------------------------------------------------

DO $$
DECLARE
    ann UUID := (SELECT auth_id FROM ids WHERE who = 'Ann');
    ben UUID := (SELECT auth_id FROM ids WHERE who = 'Ben');
    bad JSONB := jsonb_build_object('user_id', ann, 'valid', false);
    good JSONB := jsonb_build_object('user_id', ann, 'valid', true);
    i INT;
BEGIN
    RAISE NOTICE 'lockout: password hook';
    FOR i IN 1..9 LOOP
        IF public.hook_password_attempt(bad)->>'decision' <> 'continue' THEN
            PERFORM tests.fail('nine failures', 'locked at ' || i);
        END IF;
    END LOOP;
    PERFORM tests.assert_equals(public.hook_password_attempt(good)->>'decision', 'continue',
        'a success after nine failures signs in');
    FOR i IN 1..9 LOOP PERFORM public.hook_password_attempt(bad); END LOOP;
    PERFORM tests.assert_equals(public.hook_password_attempt(bad)->>'decision', 'reject',
        'the count restarted, and the tenth failure locks');
    PERFORM tests.assert_equals(public.hook_password_attempt(good)->>'decision', 'reject',
        'a correct password is refused while locked');
    PERFORM public.hook_password_attempt(bad);
    PERFORM tests.assert_equals(
        (SELECT count(*)::int FROM public.login_attempts WHERE user_id = ann), 10,
        'attempts while locked do not extend the lock');
    PERFORM tests.assert_equals(
        public.hook_password_attempt(jsonb_build_object('user_id', ben, 'valid', true))->>'decision',
        'continue', 'other accounts are unaffected');
    UPDATE public.login_attempts SET attempted_at = now() - interval '16 minutes' WHERE user_id = ann;
    PERFORM tests.assert_equals(public.hook_password_attempt(good)->>'decision', 'continue',
        'the lock ends after 15 minutes');

    INSERT INTO public.login_attempts (user_id, attempted_at)
    VALUES (ann, now() - interval '31 days'), (ann, now() - interval '29 days');
    PERFORM tests.assert_equals(public.cleanup_login_attempts(30), 1, 'cleanup keeps 30 days');
    PERFORM tests.assert_equals(public.cleanup_login_attempts(-1), 1,
        'a negative retention is treated as one day');
    PERFORM tests.assert_equals(public.health_check_ping(), true, 'health ping answers');
END
$$;
RESET ROLE;

-- ---- Sign-in records --------------------------------------------------------

CREATE TEMP TABLE audit AS
SELECT v.* FROM ids a, ids b, LATERAL (VALUES
    ('own login', json_build_object('actor_id', a.auth_id, 'actor_username', 'a@example.com'), 1),
    ('deletion', json_build_object('actor_id', '00000000-0000-0000-0000-000000000000',
        'traits', json_build_object('user_id', a.auth_id, 'user_email', 'A@example.com')), 0),
    ('failed login', json_build_object('actor_username', 'A@Example.com'), 0),
    ('other login', json_build_object('actor_id', b.auth_id, 'actor_username', 'b@example.com'), 29),
    ('old login', json_build_object('actor_id', b.auth_id, 'actor_username', 'b@example.com'), 31),
    ('admin', json_build_object('actor_id', '00000000-0000-0000-0000-000000000000'), 1),
    ('gone', json_build_object('actor_id', gen_random_uuid(), 'actor_username', 'x@example.com'), 1)
) v (what, payload, days)
WHERE a.who = 'Ann' AND b.who = 'Ben';
INSERT INTO auth.audit_log_entries (payload, created_at, ip_address)
SELECT jsonb_set(payload::jsonb, '{action}', to_jsonb(what))::json, now() - make_interval(days => days),
       '203.0.113.7' FROM audit;
GRANT SELECT ON auth.audit_log_entries TO service_role;
SET ROLE service_role;
DO $$
DECLARE
    ann UUID := (SELECT auth_id FROM ids WHERE who = 'Ann');
    left_over CONSTANT TEXT :=
        'SELECT string_agg(payload->>''action'', '','' ORDER BY payload->>''action'') FROM auth.audit_log_entries';
    actions TEXT;
BEGIN
    RAISE NOTICE 'audit log: erasure and retention';
    PERFORM tests.assert_equals(public.delete_auth_audit_entries(ann, 'a@example.com'), 3,
        'every record of the person goes, the one of the deletion included');
    EXECUTE left_over INTO actions;
    PERFORM tests.assert_equals(actions, 'admin,gone,old login,other login', 'and nobody else''s');
    PERFORM tests.assert_equals(public.delete_auth_audit_entries(gen_random_uuid(), ''), 0,
        'an account without an address matches nothing by address');
    PERFORM tests.assert_equals(public.cleanup_auth_audit_log(30), 2,
        'the daily run removes old records and those of accounts that are gone');
    EXECUTE left_over INTO actions;
    PERFORM tests.assert_equals(actions, 'admin,other login', 'and keeps the recent rest');
END
$$;
RESET ROLE;

INSERT INTO public.login_attempts (user_id) SELECT auth_id FROM ids WHERE who = 'Ann';
DELETE FROM auth.users WHERE id = (SELECT auth_id FROM ids WHERE who = 'Ann');
SELECT tests.assert_equals(
    (SELECT count(*)::int FROM public.login_attempts)
    + (SELECT count(*)::int FROM public.revenuecat_events
       WHERE user_id = (SELECT user_id FROM ids WHERE who = 'Ann')),
    0, 'deleting the account removes its attempts and events');

ROLLBACK;
