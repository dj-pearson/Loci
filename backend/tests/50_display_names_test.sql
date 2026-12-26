-- US-239: names never come from the email address, and every copy stays in step.

\set ON_ERROR_STOP on
BEGIN;

INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
    ('aaaaaaaa-0000-0000-0000-000000000051', 'a@example.com', '{"display_name": " Ann ", "full_name": "Ann Lee"}'),
    ('aaaaaaaa-0000-0000-0000-000000000052', 'b@example.com', '{"display_name": "", "full_name": "Ben Ode"}'),
    ('aaaaaaaa-0000-0000-0000-000000000053', 'c@example.com', '{"name": "Cy"}'),
    ('aaaaaaaa-0000-0000-0000-000000000054', 'd@example.com', '{}'),
    ('aaaaaaaa-0000-0000-0000-000000000055', 'e@example.com', NULL),
    ('aaaaaaaa-0000-0000-0000-000000000056', 'f@example.com', '{"display_name": "F@Example.com"}'),
    ('aaaaaaaa-0000-0000-0000-000000000057', NULL, jsonb_build_object('display_name', repeat('x', 80)));

SELECT tests.assert_equals(
    (SELECT string_agg(left(display_name, 8) || ':' || length(display_name), ',' ORDER BY auth_id)
     FROM public.users WHERE auth_id::text LIKE 'aaaaaaaa-0000-0000-0000-00000000005%'),
    'Ann:3,Ben Ode:7,Cy:2,User:4,User:4,User:4,xxxxxxxx:50',
    'display_name, then full_name, then name, then User; never the email; at most 50');

UPDATE public.users SET subscription_tier = 'family'
WHERE auth_id = 'aaaaaaaa-0000-0000-0000-000000000051';
SELECT tests.act_as('aaaaaaaa-0000-0000-0000-000000000051');
SET ROLE authenticated;
DO $$
DECLARE
    home UUID := (public.create_household('Home')).id;
    v public.loci;
BEGIN
    INSERT INTO public.loci (user_id, household_id, is_shared, location)
    VALUES (public.current_user_id(), home, true, 'SRID=4326;POINT(1 1)') RETURNING * INTO v;
    UPDATE public.users SET display_name = '  Annie ' WHERE auth_id = auth.uid();
    PERFORM tests.assert_equals((SELECT display_name FROM public.household_members), 'Annie',
        'a rename reaches household_members');
    PERFORM tests.assert_equals(
        (SELECT created_by_name = 'Annie' AND updated_at > v.updated_at FROM public.loci), true,
        'and loci, moving updated_at so co-members refresh');
    UPDATE public.users SET display_name = '  ' WHERE auth_id = auth.uid();
    PERFORM tests.assert_equals((SELECT display_name FROM public.users), 'Annie',
        'a blank name is ignored');
    UPDATE public.users SET display_name = 'a@example.com' WHERE auth_id = auth.uid();
    PERFORM tests.assert_equals((SELECT display_name FROM public.users), 'User',
        'the account email is never stored as a name');
END
$$;
RESET ROLE;

ROLLBACK;
