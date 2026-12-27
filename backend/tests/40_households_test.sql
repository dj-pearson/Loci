-- US-233, US-234, US-235: creating, joining, sharing and leaving a household.

\set ON_ERROR_STOP on
BEGIN;

CREATE TEMP TABLE ids AS
SELECT tests.make_user('Olga', 'family') AS olga, tests.make_user('Max') AS max,
       tests.make_user('Pam', 'premium') AS pam, tests.make_user('Eve', 'family') AS eve,
       NULL::uuid AS home;
GRANT SELECT, UPDATE ON ids TO authenticated, service_role;

-- ---- create_household ------------------------------------------------------

SELECT tests.act_as_user((SELECT max FROM ids));
SET ROLE authenticated;
SELECT tests.assert_error($q$SELECT public.create_household('Max home')$q$,
    'P0001', 'a free user cannot create a household', 'family_required');
RESET ROLE;
SELECT tests.act_as_user((SELECT pam FROM ids));
SET ROLE authenticated;
SELECT tests.assert_error($q$SELECT public.create_household('Pam home')$q$,
    'P0001', 'a premium user cannot create a household', 'family_required');
RESET ROLE;

SELECT tests.act_as_user((SELECT olga FROM ids));
SET ROLE authenticated;
SELECT tests.assert_error($q$SELECT public.create_household('   ')$q$,
    'P0001', 'a blank name is rejected', 'invalid_name');
SELECT tests.assert_error($q$SELECT public.create_household(repeat('x', 51))$q$,
    'P0001', 'a 51-character name is rejected', 'invalid_name');
SELECT tests.assert_error(
    $q$INSERT INTO public.households (name, owner_id) SELECT 'Direct', olga FROM ids$q$,
    '42501', 'a direct household insert is denied');
UPDATE ids SET home = (public.create_household('  Olga home ')).id;
DO $$
BEGIN
    PERFORM tests.assert_equals(
        (SELECT name FROM public.households WHERE id = (SELECT home FROM ids)),
        'Olga home', 'the household exists, trimmed, and its owner can read it');
    PERFORM tests.assert_equals(
        (SELECT string_agg(role || ':' || display_name, ',') FROM public.household_members),
        'owner:Olga', 'exactly one owner membership exists');
    PERFORM tests.assert_error($q$SELECT public.create_household('Second')$q$,
        'P0001', 'a second household is refused', 'already_in_household');
    PERFORM tests.assert_error(
        $q$INSERT INTO public.household_invites (household_id, code) SELECT home, 'AAAAAA' FROM ids$q$,
        '42501', 'the owner cannot write the invite code');
    PERFORM tests.assert_error(
        $q$INSERT INTO public.household_members (household_id, user_id, display_name)
           SELECT home, eve, 'Eve' FROM ids$q$,
        '42501', 'the owner cannot enrol somebody else');
    UPDATE public.households SET name = 'Renamed';
    PERFORM tests.assert_equals((SELECT name FROM public.households), 'Renamed',
        'the owner can rename the household');
END
$$;
RESET ROLE;

-- ---- accept_household_invite -----------------------------------------------

INSERT INTO public.household_invites (household_id, code, expires_at)
SELECT home, 'GOODCD', now() + interval '1 hour' FROM ids;
SET ROLE service_role;
DO $$
DECLARE
    v ids;
    r JSONB;
BEGIN
    SELECT * INTO v FROM ids;
    PERFORM tests.assert_equals(public.accept_household_invite('NOPE22', v.max)->>'status',
        'invalid_code', 'unknown code');
    PERFORM tests.assert_equals(public.accept_household_invite('GOODCD', gen_random_uuid())->>'status',
        'profile_missing', 'unknown user');
    r := public.accept_household_invite(' goodcd ', v.max);
    PERFORM tests.assert_equals(r, jsonb_build_object('status', 'ok', 'household_id', v.home,
        'household_name', 'Renamed', 'role', 'member'), 'a valid code joins');
    PERFORM tests.assert_equals(public.accept_household_invite('GOODCD', v.max)->>'status',
        'ok', 'accepting twice is a success');
    PERFORM tests.assert_equals(
        (SELECT count(*)::int FROM public.household_members WHERE user_id = v.max),
        1, 'and adds one row');

    UPDATE public.users SET subscription_tier = 'free' WHERE id = v.olga;
    PERFORM tests.assert_equals(public.accept_household_invite('GOODCD', v.pam)->>'status',
        'owner_plan_inactive', 'a lapsed owner cannot add people');
    UPDATE public.users SET subscription_tier = 'family' WHERE id = v.olga;

    UPDATE public.household_invites SET expires_at = now() - interval '1 second' WHERE household_id = v.home;
    PERFORM tests.assert_equals(public.accept_household_invite('GOODCD', v.pam)->>'status',
        'expired', 'expired code');
    UPDATE public.household_invites SET expires_at = now() + interval '1 hour' WHERE household_id = v.home;
END
$$;
RESET ROLE;

-- ---- Who sees the invite code ----------------------------------------------

SELECT tests.act_as_user((SELECT max FROM ids));
SET ROLE authenticated;
SELECT tests.assert_equals(
    (SELECT concat_ws(',', h.name, h.invite_code, h.invite_expires_at IS NULL) FROM public.households h),
    'Renamed,t', 'a member reads the household but not its invite code');
SELECT tests.assert_error('SELECT * FROM public.household_invites', '42501',
    'clients cannot read the invite table');
SELECT tests.assert_equals(
    public.invite_code(ROW((SELECT home FROM ids), 'x', (SELECT max FROM ids), now())::public.households),
    NULL::text, 'a forged row naming the caller as owner reveals nothing');
RESET ROLE;
SELECT tests.act_as_user((SELECT olga FROM ids));
SET ROLE authenticated;
SELECT tests.assert_equals(
    (SELECT concat_ws(',', h.invite_code, h.invite_expires_at > now()) FROM public.households h),
    'GOODCD,t', 'the owner reads the code and its expiry');
RESET ROLE;

SELECT tests.act_as_user((SELECT eve FROM ids));
SET ROLE authenticated;
CREATE TEMP TABLE eve_home AS SELECT (public.create_household('Eve home')).id;
RESET ROLE;
SELECT tests.assert_equals(
    public.accept_household_invite('GOODCD', (SELECT eve FROM ids))->>'status',
    'already_in_household', 'a member of another household cannot join');

DO $$
DECLARE
    v_home UUID := (SELECT home FROM ids);
    i INT;
BEGIN
    FOR i IN 1..4 LOOP
        PERFORM tests.assert_equals(
            public.accept_household_invite('GOODCD', tests.make_user('Kid' || i))->>'status',
            'ok', 'member ' || (i + 2) || ' joins');
    END LOOP;
    PERFORM tests.assert_equals(
        public.accept_household_invite('GOODCD', (SELECT pam FROM ids))->>'status',
        'full', 'the 7th member is refused by the function');
    PERFORM tests.assert_error(
        format($q$INSERT INTO public.household_members (household_id, user_id, display_name)
                  SELECT %L, pam, 'Pam' FROM ids$q$, v_home),
        'P0001', 'the 7th member is refused by the table', 'full');
END
$$;

-- ---- Sharing ---------------------------------------------------------------

SELECT tests.act_as_user((SELECT eve FROM ids));
SET ROLE authenticated;
SELECT tests.assert_error(
    $q$INSERT INTO public.loci (user_id, household_id, location, is_shared, created_by_name)
       SELECT eve, home, 'SRID=4326;POINT(1 1)', true, 'Mom' FROM ids$q$,
    '42501', 'a non-member cannot insert into a household');
INSERT INTO public.loci (user_id, location) SELECT eve, 'SRID=4326;POINT(1 1)' FROM ids;
SELECT tests.assert_error(
    $q$UPDATE public.loci SET household_id = (SELECT home FROM ids), is_shared = true$q$,
    '42501', 'a non-member cannot move a note into a household');
RESET ROLE;

SELECT tests.act_as_user((SELECT max FROM ids));
SET ROLE authenticated;
SELECT tests.assert_error(
    $q$INSERT INTO public.loci (user_id, location, is_shared)
       SELECT max, 'SRID=4326;POINT(1 1)', true FROM ids$q$,
    '23514', 'a shared note needs a household');
INSERT INTO public.loci (id, user_id, household_id, location, is_shared, created_by_name)
SELECT v.id::uuid, ids.max, ids.home, 'SRID=4326;POINT(1 1)', v.shared, 'Mom'
FROM ids, (VALUES ('eeeeeeee-0000-0000-0000-0000000000a1', true),
                  ('eeeeeeee-0000-0000-0000-0000000000a2', true),
                  ('eeeeeeee-0000-0000-0000-0000000000a3', false)) v (id, shared);
UPDATE public.loci SET created_by_name = 'Dad' WHERE id = 'eeeeeeee-0000-0000-0000-0000000000a1';
SELECT tests.assert_equals(
    (SELECT string_agg(DISTINCT created_by_name, ',') FROM public.loci), 'Max',
    'the author name cannot be forged on insert or update');
INSERT INTO storage.objects (bucket_id, name)
SELECT 'loci-audio', ids.max || '/' || v.name
FROM ids, (VALUES ('eeeeeeee-0000-0000-0000-0000000000a1.m4a'),
                  ('EEEEEEEE-0000-0000-0000-0000000000A2.m4a'),
                  ('eeeeeeee-0000-0000-0000-0000000000a3.m4a')) v (name);
DO $$
DECLARE
    v_bad TEXT;
BEGIN
    RAISE NOTICE 'storage: uploads have the shape <user id>/<note id>.m4a';
    FOREACH v_bad IN ARRAY ARRAY[
        'not-a-uuid.m4a', 'nested/eeeeeeee-0000-0000-0000-0000000000a1.m4a',
        'eeeeeeee-0000-0000-0000-0000000000a1.m4a/x', 'eeeeeeee-0000-0000-0000-0000000000a1.mp3',
        'eeeeeeee-0000-0000-0000-0000000000a1.m4a ']
    LOOP
        PERFORM tests.assert_error(
            format($q$INSERT INTO storage.objects (bucket_id, name) SELECT 'loci-audio', max || %L FROM ids$q$,
                   '/' || v_bad),
            '42501', 'refused: ' || v_bad);
    END LOOP;
    PERFORM tests.assert_error(
        format($q$INSERT INTO storage.objects (bucket_id, name) VALUES ('loci-audio', %L)$q$,
               upper((SELECT max FROM ids)::text) || '/eeeeeeee-0000-0000-0000-0000000000a4.m4a'),
        '42501', 'refused: the user id in another letter case');
    PERFORM tests.assert_error(
        $q$UPDATE storage.objects SET name = split_part(name, '/', 1) || '/sub/' || split_part(name, '/', 2)
           WHERE name LIKE '%a3.m4a'$q$,
        '42501', 'a rename into a subfolder is refused');
END
$$;
RESET ROLE;
-- Names written before 023. Older objects keep working; deletion copes with them.
INSERT INTO storage.objects (bucket_id, name)
SELECT 'loci-audio', ids.max || '/' || v.name
FROM ids, (VALUES ('not-a-uuid.m4a'), ('nested/eeeeeeee-0000-0000-0000-0000000000a1.m4a')) v (name);
SET ROLE authenticated;
SELECT tests.assert_equals((SELECT count(*)::int FROM storage.objects), 5,
    'the author reads all of their own objects');
RESET ROLE;

SELECT tests.act_as_user((SELECT olga FROM ids));
SET ROLE authenticated;
DO $$
BEGIN
    RAISE NOTICE 'storage: a co-member reads shared recordings only';
    PERFORM tests.assert_equals(
        (SELECT string_agg(lower(split_part(name, '/', 2)), ',' ORDER BY lower(name)) FROM storage.objects),
        'eeeeeeee-0000-0000-0000-0000000000a1.m4a,eeeeeeee-0000-0000-0000-0000000000a2.m4a',
        'shared notes only, in either letter case');
END
$$;
RESET ROLE;

-- Sharing somebody else's note id from one's own folder grants nothing.
UPDATE public.loci SET is_shared = false WHERE id = 'eeeeeeee-0000-0000-0000-0000000000a2';
SET ROLE authenticated;
SELECT tests.assert_equals((SELECT count(*)::int FROM storage.objects), 1,
    'un-sharing removes access to the recording at once');
SELECT tests.assert_equals((SELECT count(*)::int FROM public.loci), 1,
    'and to the note');
RESET ROLE;

-- ---- Push notification claim -----------------------------------------------

UPDATE public.users SET apns_token = 'tok-olga' WHERE id = (SELECT olga FROM ids);
UPDATE public.users SET fcm_token = 'tok-max' WHERE id = (SELECT max FROM ids);
SET ROLE service_role;
DO $$
DECLARE
    v ids;
    shared_id UUID := 'eeeeeeee-0000-0000-0000-0000000000a1';
    r JSONB;
BEGIN
    SELECT * INTO v FROM ids;
    PERFORM tests.assert_equals(public.claim_share_notification(shared_id, v.olga)->>'status',
        'not_author', 'only the author can announce a note');
    PERFORM tests.assert_equals(
        public.claim_share_notification('eeeeeeee-0000-0000-0000-0000000000a3', v.max)->>'status',
        'not_shared', 'a private note is not announced');
    PERFORM tests.assert_equals(public.claim_share_notification(gen_random_uuid(), v.max)->>'status',
        'not_found', 'an unknown note');
    r := public.claim_share_notification(shared_id, v.max);
    PERFORM tests.assert_equals(r - 'recipients', '{"status": "claimed", "author_name": "Max"}'::jsonb,
        'the first call claims it');
    PERFORM tests.assert_equals(
        r->'recipients', jsonb_build_array(jsonb_build_object('user_id', v.olga,
            'devices', '[{"platform": "ios", "token": "tok-olga"}]'::jsonb)),
        'recipients are the other members with a phone');
    PERFORM tests.assert_equals(public.claim_share_notification(shared_id, v.max)->>'status',
        'already_sent', 'a repeat call sends nothing');
END
$$;
RESET ROLE;

-- ---- Leaving ---------------------------------------------------------------

SELECT tests.act_as_user((SELECT olga FROM ids));
SET ROLE authenticated;
DO $$
DECLARE
    affected INT;
    before TIMESTAMPTZ := clock_timestamp();
BEGIN
    RAISE NOTICE 'households: leaving ends sharing';
    DELETE FROM public.household_members WHERE user_id = (SELECT olga FROM ids);
    GET DIAGNOSTICS affected = ROW_COUNT;
    PERFORM tests.assert_equals(affected, 0, 'the owner cannot remove their own membership');

    DELETE FROM public.household_members WHERE user_id = (SELECT max FROM ids);
    GET DIAGNOSTICS affected = ROW_COUNT;
    PERFORM tests.assert_equals(affected, 1, 'the owner can remove a member');
    PERFORM tests.assert_equals((SELECT count(*)::int FROM public.loci), 0,
        'remaining members see none of the former member''s notes');
    PERFORM tests.assert_equals((SELECT count(*)::int FROM storage.objects), 0,
        'nor any of their recordings');
    PERFORM set_config('tests.before', before::text, true);
END
$$;
RESET ROLE;
SELECT tests.act_as_user((SELECT max FROM ids));
SET ROLE authenticated;
SELECT tests.assert_equals(
    (SELECT count(*)::int FROM public.loci
     WHERE household_id IS NULL AND NOT is_shared
       AND updated_at >= current_setting('tests.before')::timestamptz),
    3, 'the former member receives the cleared notes on their next pull');
SELECT tests.assert_equals((SELECT count(*)::int FROM public.households), 0,
    'the former member no longer sees the household');
RESET ROLE;

-- ---- Household delete and account delete -----------------------------------

SELECT public.accept_household_invite('GOODCD', (SELECT max FROM ids));
UPDATE public.loci SET household_id = (SELECT home FROM ids), is_shared = true
WHERE user_id = (SELECT max FROM ids);
SELECT tests.act_as_user((SELECT olga FROM ids));
SET ROLE authenticated;
DELETE FROM public.households;
RESET ROLE;
SELECT tests.assert_equals((SELECT count(*)::int FROM public.households WHERE id = (SELECT home FROM ids)),
    0, 'the owner can delete the household');
SELECT tests.assert_equals(
    (SELECT count(*)::int FROM public.loci WHERE user_id = (SELECT max FROM ids)
        AND household_id IS NULL AND NOT is_shared),
    3, 'deleting it un-shares every note and keeps them');

-- An owner deleting their account hands the household to the member who joined first.
INSERT INTO public.household_invites (household_id, code, expires_at)
SELECT id, 'EVECDE', now() + interval '1 hour' FROM eve_home;
CREATE TEMP TABLE zed AS SELECT tests.make_user('Zed') AS id;
SELECT public.accept_household_invite('EVECDE', (SELECT max FROM ids));
SELECT public.accept_household_invite('EVECDE', (SELECT id FROM zed));
UPDATE public.household_members SET joined_at = now() - interval '2 days'
WHERE user_id = (SELECT max FROM ids);
UPDATE public.household_members SET joined_at = now() - interval '1 day'
WHERE user_id = (SELECT id FROM zed);
-- Eve's membership is the oldest, as the creator's is.
UPDATE public.household_members SET joined_at = now() - interval '3 days'
WHERE user_id = (SELECT eve FROM ids);
UPDATE public.loci SET household_id = (SELECT id FROM eve_home), is_shared = true
WHERE user_id IN (SELECT unnest(ARRAY[max, eve]) FROM ids);

DELETE FROM auth.users WHERE id = (SELECT auth_id FROM public.users WHERE id = (SELECT eve FROM ids));
SELECT tests.assert_equals(
    (SELECT count(*)::int FROM public.users WHERE id = (SELECT eve FROM ids))
    + (SELECT count(*)::int FROM public.loci WHERE user_id = (SELECT eve FROM ids))
    + (SELECT count(*)::int FROM public.household_members WHERE user_id = (SELECT eve FROM ids)),
    0, 'deleting the owner removes their profile, notes and membership');
SELECT tests.assert_equals(
    (SELECT owner_id FROM public.households WHERE id = (SELECT id FROM eve_home)),
    (SELECT max FROM ids), 'the household passes to the longest-standing member');
SELECT tests.assert_equals(
    (SELECT string_agg(u.display_name || ':' || hm.role, ',' ORDER BY u.display_name)
     FROM public.household_members hm JOIN public.users u ON u.id = hm.user_id
     WHERE hm.household_id = (SELECT id FROM eve_home)),
    'Max:owner,Zed:member', 'who becomes the owner, and the rest stay members');
SELECT tests.assert_equals(
    (SELECT count(*)::int FROM public.loci WHERE user_id = (SELECT max FROM ids)
        AND is_shared AND household_id = (SELECT id FROM eve_home)),
    3, 'the other members'' shared notes stay shared');
SELECT tests.act_as_user((SELECT max FROM ids));
SET ROLE authenticated;
SELECT tests.assert_equals((SELECT h.invite_code FROM public.households h), 'EVECDE',
    'the new owner can read and manage the invite');
RESET ROLE;

DELETE FROM auth.users WHERE id = (SELECT auth_id FROM public.users WHERE id = (SELECT max FROM ids));
SELECT tests.assert_equals(
    (SELECT owner_id FROM public.households WHERE id = (SELECT id FROM eve_home)),
    (SELECT id FROM zed), 'and on to the next one');
SELECT tests.assert_equals(
    (SELECT count(*)::int FROM public.loci WHERE user_id = (SELECT max FROM ids)),
    0, 'the departed owner''s notes go with them');

UPDATE public.loci SET household_id = (SELECT id FROM eve_home), is_shared = true
WHERE user_id = (SELECT id FROM zed);
DELETE FROM auth.users WHERE id = (SELECT auth_id FROM public.users WHERE id = (SELECT id FROM zed));
SELECT tests.assert_equals(
    (SELECT count(*)::int FROM public.households WHERE id = (SELECT id FROM eve_home))
    + (SELECT count(*)::int FROM public.household_invites WHERE household_id = (SELECT id FROM eve_home)),
    0, 'the household and its invite go when its last member does');
SELECT tests.assert_equals(
    (SELECT count(*)::int FROM public.loci WHERE is_shared OR household_id IS NOT NULL),
    0, 'and nothing is left shared');

ROLLBACK;
