-- US-197: every phone of an account gets its pushes, and signs out only itself.

\set ON_ERROR_STOP on
BEGIN;

CREATE TEMP TABLE ids AS SELECT tests.make_user('Ann') AS ann, tests.make_user('Ben') AS ben;
CREATE FUNCTION pg_temp.phones(p_user UUID) RETURNS TEXT LANGUAGE sql AS $$
    SELECT string_agg(platform || ':' || token, ',' ORDER BY token)
    FROM public.push_devices WHERE user_id = p_user
$$;

SELECT tests.act_as_user((SELECT ann FROM ids));
SET ROLE authenticated;
SELECT public.register_push_token('ios', 'phone');
SELECT public.register_push_token('ios', 'ipad');
SELECT public.register_push_token('android', 'pixel');
SELECT public.register_push_token('ios', 'phone');
SELECT tests.assert_error('SELECT * FROM public.push_devices', '42501', 'clients read no tokens');
SELECT tests.assert_error($q$SELECT public.register_push_token('web', 'x')$q$, '23514', 'an unknown platform');
SELECT tests.assert_error($q$SELECT public.register_push_token('ios', '')$q$, '23514', 'an empty token');
SELECT tests.assert_error($q$SELECT public.register_push_token('ios', NULL)$q$, '23502', 'no token');
RESET ROLE;
SELECT tests.assert_equals(pg_temp.phones((SELECT ann FROM ids)), 'ios:ipad,ios:phone,android:pixel',
    'a second phone joins the first');

SET ROLE authenticated;
SELECT public.unregister_push_token('ipad');
RESET ROLE;
SELECT tests.assert_equals(pg_temp.phones((SELECT ann FROM ids)), 'ios:phone,android:pixel',
    'signing out on one leaves the others');

SELECT tests.act_as_user((SELECT ben FROM ids));
SET ROLE authenticated;
SELECT public.unregister_push_token('phone');
SELECT public.register_push_token('android', 'pixel');
SELECT public.register_push_token('ios', 'pixel');
RESET ROLE;
SELECT tests.assert_equals(pg_temp.phones((SELECT ann FROM ids)), 'ios:phone,android:pixel',
    'nobody signs out somebody else''s phone, or takes it over by knowing its token');
SELECT tests.assert_equals(pg_temp.phones((SELECT ben FROM ids)), NULL::text, 'Ben has no phone yet');

-- Ann signs out on the Pixel, then Ben signs in on it.
SELECT tests.act_as_user((SELECT ann FROM ids));
SET ROLE authenticated;
SELECT public.unregister_push_token('pixel');
RESET ROLE;
SELECT tests.act_as_user((SELECT ben FROM ids));
SET ROLE authenticated;
SELECT public.register_push_token('android', 'pixel');
RESET ROLE;
SELECT tests.assert_equals(pg_temp.phones((SELECT ann FROM ids)), 'ios:phone',
    'a phone its account let go of');
SELECT tests.assert_equals(pg_temp.phones((SELECT ben FROM ids)), 'android:pixel',
    'can be registered by the next account');

SET ROLE authenticated;
SELECT count(public.register_push_token('android', 'p' || lpad(n::text, 2, '0'))) FROM generate_series(1, 12) n;
RESET ROLE;
SELECT tests.assert_equals((SELECT string_agg(token, ',' ORDER BY token) FROM public.push_devices
                            WHERE user_id = (SELECT ben FROM ids)),
    'p03,p04,p05,p06,p07,p08,p09,p10,p11,p12', 'the ten newest are kept');

-- ---- A client that still writes the columns -------------------------------

SELECT tests.act_as_user((SELECT ann FROM ids));
SET ROLE authenticated;
UPDATE public.users SET apns_token = 'old-app' WHERE auth_id = auth.uid();
UPDATE public.users SET fcm_token = 'old-droid' WHERE auth_id = auth.uid();
RESET ROLE;
SELECT tests.assert_equals(pg_temp.phones((SELECT ann FROM ids)), 'ios:old-app,android:old-droid',
    'a written token is the only one on its platform');
SET ROLE authenticated;
UPDATE public.users SET apns_token = NULL WHERE auth_id = auth.uid();
UPDATE public.users SET display_name = 'Annie' WHERE auth_id = auth.uid();
RESET ROLE;
SELECT tests.assert_equals(pg_temp.phones((SELECT ann FROM ids)), 'android:old-droid',
    'NULL leaves none there, and other writes change nothing');

SELECT tests.act_as_user((SELECT ben FROM ids));
SET ROLE authenticated;
UPDATE public.users SET fcm_token = 'old-droid' WHERE auth_id = auth.uid();
RESET ROLE;
SELECT tests.assert_equals(pg_temp.phones((SELECT ann FROM ids)), 'android:old-droid',
    'nor does writing somebody else''s token to the column take it');

DELETE FROM auth.users WHERE id = (SELECT auth_id FROM public.users WHERE id = (SELECT ann FROM ids));
SELECT tests.assert_equals((SELECT count(*)::int FROM public.push_devices WHERE token = 'old-droid'), 0,
    'deleting the account forgets its phones');

ROLLBACK;
