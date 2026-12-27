-- US-236, US-237, US-238: wire format, tombstones, cursor and the free-tier cap.

\set ON_ERROR_STOP on
BEGIN;

CREATE TEMP TABLE ids AS
SELECT tests.make_user('Ann', 'premium') AS ann, tests.make_user('Ben') AS ben,
       tests.make_user('Fay') AS fay;
GRANT SELECT ON ids TO authenticated;

-- ---- Coordinates -----------------------------------------------------------

SELECT tests.act_as_user((SELECT ann FROM ids));
SET ROLE authenticated;

INSERT INTO public.loci (id, user_id, location, transcription, category, client_updated_at)
SELECT 'eeeeeeee-0000-0000-0000-000000000001', ann, 'SRID=4326;POINT(-122.4194 37.7749)',
       'spare key', 'HOME', now() - interval '1 hour' FROM ids;

DO $$
DECLARE
    v public.loci;
    before TIMESTAMPTZ;
BEGIN
    SELECT * INTO v FROM public.loci WHERE id = 'eeeeeeee-0000-0000-0000-000000000001';
    PERFORM tests.assert_equals(v.latitude, 37.7749::float8, 'latitude reads back');
    PERFORM tests.assert_equals(v.longitude, (-122.4194)::float8, 'longitude reads back');
    PERFORM tests.assert_equals(v.category, 'home', 'category is lowercased');
    PERFORM tests.assert_equals(v.created_by_name, 'Ann', 'author name is filled in');
    PERFORM tests.assert_error(
        $q$UPDATE public.loci SET latitude = 0$q$, '428C9', 'latitude cannot be written');

    RAISE NOTICE 'loci: server clock';
    before := clock_timestamp();
    UPDATE public.loci SET updated_at = '2001-01-01', client_updated_at = '2099-01-01',
        created_at = '2001-01-01', transcription = 'edited' WHERE id = v.id RETURNING * INTO v;
    PERFORM tests.assert_equals(v.updated_at >= before AND v.updated_at <= clock_timestamp(), true,
        'updated_at is the server clock whatever the client sent');
    PERFORM tests.assert_equals(v.client_updated_at <= clock_timestamp(), true,
        'a future client_updated_at is clamped');
    PERFORM tests.assert_equals(v.created_at > '2002-01-01', true, 'created_at does not move');
END
$$;

-- ---- Conflicts, as PostgREST upserts them ----------------------------------

INSERT INTO public.loci (id, user_id, location, transcription, client_updated_at)
SELECT 'eeeeeeee-0000-0000-0000-000000000001', ann, 'SRID=4326;POINT(0 0)', 'older offline edit',
       now() - interval '1 day' FROM ids
ON CONFLICT (id) DO UPDATE SET location = excluded.location, transcription = excluded.transcription,
    client_updated_at = excluded.client_updated_at;
SELECT tests.assert_equals(
    (SELECT transcription || ' ' || longitude FROM public.loci
     WHERE id = 'eeeeeeee-0000-0000-0000-000000000001'),
    'edited -122.4194', 'an older edit does not replace a newer one');

-- ---- A recording survives an edit from a device that has not seen it --------

UPDATE public.loci SET audio_url = 'a/1.m4a', client_updated_at = clock_timestamp()
WHERE id = 'eeeeeeee-0000-0000-0000-000000000001';
UPDATE public.loci SET audio_url = NULL, transcription = 'typo fixed', client_updated_at = clock_timestamp()
WHERE id = 'eeeeeeee-0000-0000-0000-000000000001';
SELECT tests.assert_equals(
    (SELECT transcription || ' ' || audio_url FROM public.loci
     WHERE id = 'eeeeeeee-0000-0000-0000-000000000001'),
    'typo fixed a/1.m4a', 'an edit without a path keeps the recording');
UPDATE public.loci SET audio_url = 'a/2.m4a', client_updated_at = clock_timestamp()
WHERE id = 'eeeeeeee-0000-0000-0000-000000000001';
SELECT tests.assert_equals((SELECT audio_url FROM public.loci), 'a/2.m4a', 'a new path replaces the old one');

-- ---- Delete on device A, sync on device B ----------------------------------

CREATE TEMP TABLE cursor_b AS SELECT max(updated_at) AS at FROM public.loci;
CREATE TEMP TABLE device_b AS SELECT id FROM public.loci;
SELECT tests.assert_equals((SELECT count(*)::int FROM device_b), 1, 'device B holds the note');

UPDATE public.loci SET deleted_at = '2001-01-01', client_updated_at = clock_timestamp()
WHERE id = 'eeeeeeee-0000-0000-0000-000000000001';

DELETE FROM device_b d USING public.loci l
WHERE l.id = d.id AND l.deleted_at IS NOT NULL AND l.updated_at > (SELECT at FROM cursor_b);
SELECT tests.assert_equals((SELECT count(*)::int FROM device_b), 0,
    'the next incremental pull removes it from device B');
SELECT tests.assert_equals(
    (SELECT transcription = '' AND location_name IS NULL AND audio_url IS NULL
        AND deleted_at > now() - interval '1 minute' FROM public.loci
     WHERE id = 'eeeeeeee-0000-0000-0000-000000000001'),
    true, 'a tombstone carries server time and no content');

INSERT INTO public.loci (id, user_id, location, transcription, client_updated_at)
SELECT 'eeeeeeee-0000-0000-0000-000000000001', ann, 'SRID=4326;POINT(0 0)', 'late',
       now() - interval '1 minute' FROM ids
ON CONFLICT (id) DO UPDATE SET transcription = excluded.transcription,
    deleted_at = excluded.deleted_at, client_updated_at = excluded.client_updated_at;
SELECT tests.assert_equals(
    (SELECT deleted_at IS NOT NULL FROM public.loci
     WHERE id = 'eeeeeeee-0000-0000-0000-000000000001'),
    true, 'an edit made before the delete does not bring the note back');

RESET ROLE;

-- ---- Free tier cap ---------------------------------------------------------

SELECT tests.act_as_user((SELECT ben FROM ids));
SET ROLE authenticated;

DO $$
DECLARE
    me UUID := (SELECT ben FROM ids);
    first_id UUID;
    archived_id UUID;
    deleted_id UUID;
BEGIN
    RAISE NOTICE 'cap: free tier';
    PERFORM tests.assert_error(
        format($q$INSERT INTO public.loci (user_id, location)
                  SELECT %L, 'SRID=4326;POINT(1 1)' FROM generate_series(1, 15)$q$, me),
        'P0001', 'one bulk insert cannot pass the cap', 'tier_limit');

    INSERT INTO public.loci (user_id, location, is_archived)
    VALUES (me, 'SRID=4326;POINT(1 1)', true) RETURNING id INTO archived_id;
    INSERT INTO public.loci (user_id, location) VALUES (me, 'SRID=4326;POINT(1 1)')
    RETURNING id INTO deleted_id;
    UPDATE public.loci SET deleted_at = now() WHERE id = deleted_id;

    INSERT INTO public.loci (user_id, location)
    SELECT me, 'SRID=4326;POINT(1 1)' FROM generate_series(1, 10);
    SELECT id INTO first_id FROM public.loci
    WHERE NOT is_archived AND deleted_at IS NULL LIMIT 1;

    PERFORM tests.assert_error(
        format($q$INSERT INTO public.loci (user_id, location)
                  VALUES (%L, 'SRID=4326;POINT(1 1)')$q$, me),
        'P0001', 'the 11th active note is rejected', 'tier_limit');
    PERFORM tests.assert_error(
        format($q$UPDATE public.loci SET is_archived = false WHERE id = %L$q$, archived_id),
        'P0001', 'un-archiving into an 11th is rejected', 'tier_limit');
    PERFORM tests.assert_error(
        format($q$UPDATE public.loci SET deleted_at = NULL WHERE id = %L$q$, deleted_id),
        'P0001', 'un-deleting into an 11th is rejected', 'tier_limit');
    PERFORM tests.assert_error(
        format($q$INSERT INTO public.loci (id, user_id, location, is_archived)
                  VALUES (%L, %L, 'SRID=4326;POINT(1 1)', false)
                  ON CONFLICT (id) DO UPDATE SET is_archived = excluded.is_archived$q$,
               archived_id, me),
        'P0001', 'un-archiving through an upsert is rejected', 'tier_limit');

    INSERT INTO public.loci (id, user_id, location, transcription)
    VALUES (first_id, me, 'SRID=4326;POINT(1 1)', 'edited at the cap')
    ON CONFLICT (id) DO UPDATE SET transcription = excluded.transcription;
    PERFORM tests.assert_equals(
        (SELECT transcription FROM public.loci WHERE id = first_id), 'edited at the cap',
        'an upsert of an existing note works at 10');
END
$$;

RESET ROLE;
UPDATE public.users SET subscription_tier = 'premium' WHERE id = (SELECT ben FROM ids);
INSERT INTO public.loci (user_id, location)
SELECT ben, 'SRID=4326;POINT(1 1)' FROM ids, generate_series(1, 5);
UPDATE public.users SET subscription_tier = 'free' WHERE id = (SELECT ben FROM ids);
SET ROLE authenticated;

DO $$
DECLARE
    me UUID := (SELECT ben FROM ids);
    v_id UUID;
    affected INT;
BEGIN
    RAISE NOTICE 'cap: lapsed user with 15 active notes';
    SELECT id INTO v_id FROM public.loci WHERE NOT is_archived AND deleted_at IS NULL LIMIT 1;
    INSERT INTO public.loci (id, user_id, location, transcription)
    VALUES (v_id, me, 'SRID=4326;POINT(1 1)', 'edited at 15')
    ON CONFLICT (id) DO UPDATE SET transcription = excluded.transcription;
    PERFORM tests.assert_equals((SELECT transcription FROM public.loci WHERE id = v_id),
        'edited at 15', 'an upsert of an existing note works at 15');
    UPDATE public.loci SET is_archived = true WHERE NOT is_archived AND deleted_at IS NULL;
    GET DIAGNOSTICS affected = ROW_COUNT;
    PERFORM tests.assert_equals(affected, 15, 'archiving always works');
END
$$;
RESET ROLE;

-- ---- Incremental pull uses its indexes -------------------------------------

UPDATE public.users SET subscription_tier = 'family' WHERE id = (SELECT fay FROM ids);
INSERT INTO public.households (id, name, owner_id)
SELECT 'dddddddd-0000-0000-0000-000000000030', 'Fay home', fay FROM ids;
INSERT INTO public.household_members (household_id, user_id, display_name, role)
SELECT 'dddddddd-0000-0000-0000-000000000030', fay, 'Fay', 'owner' FROM ids;
INSERT INTO public.loci (user_id, location, household_id, is_shared)
SELECT fay, 'SRID=4326;POINT(1 1)',
       CASE WHEN g % 2 = 0 THEN 'dddddddd-0000-0000-0000-000000000030'::uuid END, g % 2 = 0
FROM ids, generate_series(1, 10000) g;
ANALYZE public.loci;

SELECT tests.act_as_user((SELECT fay FROM ids));
SET ROLE authenticated;
DO $$
DECLARE
    q TEXT;
    line TEXT;
    plan TEXT;
    want TEXT[];
BEGIN
    FOREACH want SLICE 1 IN ARRAY ARRAY[
        ARRAY[format('user_id = %L', (SELECT fay FROM ids)), 'idx_loci_user_updated'],
        ARRAY[$w$household_id = 'dddddddd-0000-0000-0000-000000000030' AND is_shared$w$,
              'idx_loci_household_updated']
    ] LOOP
        plan := '';
        q := format('EXPLAIN SELECT * FROM public.loci WHERE %s
                     AND updated_at >= (SELECT max(updated_at) - interval ''1 ms'' FROM public.loci)
                     ORDER BY updated_at, id LIMIT 500', want[1]);
        FOR line IN EXECUTE q LOOP plan := plan || line || E'\n'; END LOOP;
        PERFORM tests.assert_equals(plan LIKE '%' || want[2] || '%', true,
            'the pull query uses ' || want[2] || E' in\n' || plan);
    END LOOP;
END
$$;
RESET ROLE;

-- ---- Purge -----------------------------------------------------------------

INSERT INTO public.loci (id, user_id, location, deleted_at)
SELECT v.id::uuid, ids.ann, 'SRID=4326;POINT(1 1)', now()
FROM ids, (VALUES ('eeeeeeee-0000-0000-0000-000000000031'),
                  ('eeeeeeee-0000-0000-0000-000000000032')) v (id);
INSERT INTO public.loci (id, user_id, location)
SELECT 'eeeeeeee-0000-0000-0000-000000000033', ann, 'SRID=4326;POINT(1 1)' FROM ids;
INSERT INTO storage.objects (bucket_id, name)
SELECT 'loci-audio', ann || '/' || upper('eeeeeeee-0000-0000-0000-000000000031') || '.m4a' FROM ids;
-- Backdate past the trigger that owns deleted_at.
SET LOCAL session_replication_role = replica;
UPDATE public.loci SET deleted_at = now() - interval '31 days'
WHERE id = 'eeeeeeee-0000-0000-0000-000000000031';
UPDATE public.loci SET deleted_at = now() - interval '29 days'
WHERE id = 'eeeeeeee-0000-0000-0000-000000000032';
SET LOCAL session_replication_role = origin;

SET ROLE service_role;
DO $$
BEGIN
    RAISE NOTICE 'purge: only old tombstones';
    PERFORM tests.assert_equals(
        (SELECT string_agg(id::text || ' ' || cardinality(audio_paths), ',')
         FROM public.expired_deleted_loci()),
        'eeeeeeee-0000-0000-0000-000000000031 1',
        'lists the 31-day tombstone with its audio object');
    PERFORM tests.assert_equals(
        public.purge_deleted_loci(ARRAY[
            'eeeeeeee-0000-0000-0000-000000000031', 'eeeeeeee-0000-0000-0000-000000000032',
            'eeeeeeee-0000-0000-0000-000000000033']::uuid[]),
        1, 'purges only the tombstone past retention');
    PERFORM tests.assert_equals(
        (SELECT count(*)::int FROM public.loci WHERE id::text LIKE 'eeeeeeee-0000-0000-0000-00000000003%'),
        2, 'the recent tombstone and the live note survive');
END
$$;
RESET ROLE;

ROLLBACK;
