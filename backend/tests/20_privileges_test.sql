-- US-231, US-232: what the API roles may do, checked against the privileges the
-- migrations themselves grant. The runner and bootstrap add none.

\set ON_ERROR_STOP on
BEGIN;

CREATE TEMP TABLE ids AS SELECT tests.make_user('Ann') AS ann, tests.make_user('Ben') AS ben;
GRANT SELECT ON ids TO authenticated, service_role;

-- ---- Catalog ---------------------------------------------------------------

DO $$
BEGIN
    RAISE NOTICE 'catalog: SECURITY DEFINER functions';
    PERFORM tests.assert_equals(
        (SELECT string_agg(p.oid::regprocedure::text, ', ')
         FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
         WHERE n.nspname = 'public' AND p.prosecdef
           AND NOT EXISTS (SELECT 1 FROM unnest(p.proconfig) c WHERE c LIKE 'search_path=%')
           AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.objid = p.oid AND d.deptype = 'e')),
        NULL::text,
        'every SECURITY DEFINER function pins search_path');
    PERFORM tests.assert_equals(
        (SELECT string_agg(p.oid::regprocedure::text, ', ')
         FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
         WHERE n.nspname = 'public'
           AND has_function_privilege('anon', p.oid, 'EXECUTE')
           AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.objid = p.oid AND d.deptype = 'e')),
        NULL::text,
        'anon can execute no application function');
    PERFORM tests.assert_equals(
        (SELECT string_agg(p.proname, ',' ORDER BY p.proname)
         FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
         WHERE n.nspname = 'public'
           AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
           AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.objid = p.oid AND d.deptype = 'e')),
        'can_read_shared_audio,create_household,current_user_household_ids,'
            'current_user_id,current_user_owned_household_ids,invite_code,invite_expires_at,'
            'register_push_token,unregister_push_token',
        'authenticated can execute exactly the documented functions');
END
$$;

DO $$
BEGIN
    RAISE NOTICE 'catalog: tables';
    PERFORM tests.assert_equals(
        (SELECT string_agg(c.relname, ', ')
         FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
         WHERE n.nspname = 'public' AND c.relkind = 'r' AND NOT c.relrowsecurity
           AND c.relname NOT IN ('spatial_ref_sys', 'schema_migrations')),
        NULL::text, 'every application table has RLS on');
    PERFORM tests.assert_equals(
        (SELECT string_agg(DISTINCT g.table_name || ':' || g.privilege_type, ', ')
         FROM information_schema.role_table_grants g
         WHERE g.table_schema = 'public' AND g.grantee = 'anon'),
        NULL::text, 'anon holds no table privilege');
    PERFORM tests.assert_equals(
        (SELECT string_agg(g.table_name || ':' || g.privilege_type, ','
                           ORDER BY g.table_name, g.privilege_type)
         FROM information_schema.role_table_grants g
         WHERE g.table_schema = 'public' AND g.grantee = 'authenticated'),
        'household_members:DELETE,household_members:SELECT,households:DELETE,households:SELECT,'
            'loci:INSERT,loci:SELECT,loci:UPDATE,users:SELECT',
        'authenticated holds exactly the documented table privileges');
    PERFORM tests.assert_equals(
        (SELECT string_agg(conrelid::regclass || '.' || conname, ', ')
         FROM pg_constraint c
         WHERE c.contype = 'f' AND c.connamespace = 'public'::regnamespace
           AND NOT EXISTS (SELECT 1 FROM pg_index i
                           WHERE i.indrelid = c.conrelid AND i.indpred IS NULL
                             AND i.indkey[0] = c.conkey[1])),
        NULL::text, 'every foreign key has an index');
END
$$;

-- A function added later must not become callable by accident.
CREATE FUNCTION public.zz_later() RETURNS INT LANGUAGE sql AS 'SELECT 1';
CREATE TABLE public.zz_later_table (id INT);
DO $$
BEGIN
    PERFORM tests.assert_equals(has_function_privilege('anon', 'public.zz_later()', 'EXECUTE'),
        false, 'a new function is not executable by anon');
    PERFORM tests.assert_equals(has_function_privilege('authenticated', 'public.zz_later()', 'EXECUTE'),
        false, 'a new function is not executable by authenticated');
    PERFORM tests.assert_equals(has_function_privilege('service_role', 'public.zz_later()', 'EXECUTE'),
        true, 'a new function is executable by service_role');
    PERFORM tests.assert_equals(has_table_privilege('authenticated', 'public.zz_later_table', 'SELECT'),
        false, 'a new table is not readable by authenticated');
END
$$;

-- ---- users columns ---------------------------------------------------------

SELECT tests.act_as_user((SELECT ann FROM ids));
SET ROLE authenticated;

DO $$
DECLARE
    affected INT;
BEGIN
    RAISE NOTICE 'users: server-owned columns';
    PERFORM tests.assert_error(
        $q$UPDATE public.users SET subscription_tier = 'family' WHERE auth_id = auth.uid()$q$,
        '42501', 'a user cannot set their own tier');
    PERFORM tests.assert_error(
        $q$UPDATE public.users SET id = gen_random_uuid() WHERE auth_id = auth.uid()$q$,
        '42501', 'a user cannot change their id');
    PERFORM tests.assert_error(
        $q$UPDATE public.users SET tier_event_at = NULL WHERE auth_id = auth.uid()$q$,
        '42501', 'a user cannot touch the tier ordering column');
    PERFORM tests.assert_error(
        $q$INSERT INTO public.users (auth_id) VALUES (gen_random_uuid())$q$,
        '42501', 'a user cannot insert a profile');
    PERFORM tests.assert_error(
        $q$DELETE FROM public.users WHERE auth_id = auth.uid()$q$,
        '42501', 'a user cannot delete their profile row');

    UPDATE public.users
    SET display_name = 'Annie', apns_token = 'a', fcm_token = 'f',
        digest_enabled = false, timezone = 'America/Chicago'
    WHERE auth_id = auth.uid();
    GET DIAGNOSTICS affected = ROW_COUNT;
    PERFORM tests.assert_equals(affected, 1, 'a user can update the client-owned columns');
END
$$;
RESET ROLE;

-- The trigger has to hold even if something re-grants table-wide UPDATE.
GRANT UPDATE ON public.users TO authenticated;
SET ROLE authenticated;
SELECT tests.assert_error(
    $q$UPDATE public.users SET subscription_tier = 'family' WHERE auth_id = auth.uid()$q$,
    '42501', 'the guard trigger holds without the column grant');
SELECT tests.assert_error(
    $q$UPDATE public.users SET tier_event_at = now() WHERE auth_id = auth.uid()$q$,
    '42501', 'the guard trigger covers tier_event_at');
RESET ROLE;
REVOKE UPDATE ON public.users FROM authenticated;

SET ROLE service_role;
UPDATE public.users SET subscription_tier = 'premium' WHERE id = (SELECT ann FROM ids);
SELECT tests.assert_equals(
    (SELECT subscription_tier FROM public.users WHERE id = (SELECT ann FROM ids)),
    'premium', 'service_role can set the tier');
RESET ROLE;

-- ---- CHECK constraints -----------------------------------------------------

SELECT tests.assert_error(
    $q$UPDATE public.users SET subscription_tier = 'gold' WHERE id = (SELECT ann FROM ids)$q$,
    '23514', 'an unknown tier is rejected');
SELECT tests.assert_error(
    $q$INSERT INTO public.loci (user_id, location, category)
       SELECT ann, 'SRID=4326;POINT(1 1)', 'secret' FROM ids$q$,
    '23514', 'an unknown category is rejected');
INSERT INTO public.households (id, name, owner_id)
SELECT 'dddddddd-0000-0000-0000-0000000000f1', 'H', ann FROM ids;
SELECT tests.assert_error(
    $q$INSERT INTO public.household_members (household_id, user_id, display_name, role)
       SELECT 'dddddddd-0000-0000-0000-0000000000f1', ben, 'Ben', 'admin' FROM ids$q$,
    '23514', 'an unknown role is rejected');

-- ---- Service functions -----------------------------------------------------

DO $$
DECLARE
    r TEXT;
    stmt TEXT;
BEGIN
    RAISE NOTICE 'functions: service only';
    FOREACH r IN ARRAY ARRAY['anon', 'authenticated'] LOOP
        FOREACH stmt IN ARRAY ARRAY[
            $q$SELECT public.cleanup_login_attempts(0)$q$,
            $q$SELECT public.hook_password_attempt('{}')$q$,
            $q$SELECT public.accept_household_invite('ABCDEF', gen_random_uuid())$q$,
            $q$SELECT public.apply_revenuecat_event('e', 't', '{}', 'family', 1)$q$,
            $q$SELECT public.apply_revenuecat_transfer('e', '{}', '{}', 1)$q$,
            $q$SELECT * FROM public.weekly_digest_batch()$q$,
            $q$SELECT public.claim_share_notification(gen_random_uuid(), gen_random_uuid())$q$,
            $q$SELECT * FROM public.expired_deleted_loci()$q$,
            $q$SELECT public.purge_deleted_loci('{}')$q$
        ] LOOP
            EXECUTE format('SET LOCAL ROLE %I', r);
            PERFORM tests.assert_error(stmt, '42501', r || ' cannot run ' || stmt);
            RESET ROLE;
        END LOOP;
        PERFORM tests.assert_equals(
            has_table_privilege(r, 'public.login_attempts', 'SELECT'), false,
            r || ' cannot read login_attempts');
    END LOOP;
    PERFORM tests.assert_equals(
        (SELECT count(*)::int FROM pg_proc WHERE proname IN
            ('nearby_loci', 'loci_clusters', 'check_auth_lockout', 'record_login_attempt')),
        0, 'retired functions are gone');
END
$$;

ROLLBACK;
