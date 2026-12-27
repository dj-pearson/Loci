-- Seed: test data for local development. Never run this against production.
--
-- Apply after the migrations:
--   psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f backend/seed.sql
-- Re-running it changes nothing.
--
-- The two accounts cannot sign in unless you choose a password for them:
--   PGOPTIONS="-c seed.password=<password>" psql "$DATABASE_URL" -f backend/seed.sql

DO $$
DECLARE
    user1_auth_id UUID := 'a1111111-1111-1111-1111-111111111111';
    user2_auth_id UUID := 'a2222222-2222-2222-2222-222222222222';
    user1_id UUID;
    user2_id UUID;
    household_id UUID := 'c1111111-1111-1111-1111-111111111111';
    seed_password TEXT := NULLIF(current_setting('seed.password', true), '');
BEGIN

INSERT INTO auth.users (id, email, raw_user_meta_data)
VALUES
    (user1_auth_id, 'alice@example.com', '{"display_name": "Alice Tester"}'),
    (user2_auth_id, 'bob@example.com', '{"display_name": "Bob Tester"}')
ON CONFLICT (id) DO NOTHING;

-- GoTrue cannot load a user whose token or date columns are NULL.
IF EXISTS (SELECT 1 FROM information_schema.columns
           WHERE table_schema = 'auth' AND table_name = 'users'
             AND column_name = 'encrypted_password') THEN
    UPDATE auth.users
    SET instance_id = '00000000-0000-0000-0000-000000000000',
        aud = 'authenticated',
        role = 'authenticated',
        raw_app_meta_data = '{"provider": "email", "providers": ["email"]}',
        email_confirmed_at = COALESCE(email_confirmed_at, now()),
        created_at = COALESCE(created_at, now()),
        updated_at = COALESCE(updated_at, now()),
        encrypted_password = CASE
            WHEN seed_password IS NULL THEN COALESCE(encrypted_password, '')
            ELSE crypt(seed_password, gen_salt('bf'))
        END,
        confirmation_token = COALESCE(confirmation_token, ''),
        recovery_token = COALESCE(recovery_token, ''),
        email_change = COALESCE(email_change, ''),
        email_change_token_new = COALESCE(email_change_token_new, '')
    WHERE id IN (user1_auth_id, user2_auth_id);
END IF;

-- The sign-up trigger has created the profiles. Alice is premium, Bob is family.
UPDATE public.users SET subscription_tier = 'premium'
WHERE auth_id = user1_auth_id RETURNING id INTO STRICT user1_id;
UPDATE public.users SET subscription_tier = 'family'
WHERE auth_id = user2_auth_id RETURNING id INTO STRICT user2_id;

-- Household: The Testers
INSERT INTO public.households (id, name, owner_id)
VALUES (household_id, 'The Testers', user2_id)
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.household_invites (household_id, code, expires_at)
VALUES (household_id, 'TEST42', now() + INTERVAL '48 hours')
ON CONFLICT ON CONSTRAINT household_invites_pkey DO NOTHING;

INSERT INTO public.household_members (household_id, user_id, display_name, role)
SELECT v.* FROM (VALUES
    (household_id, user2_id, 'Bob Tester', 'owner'),
    (household_id, user1_id, 'Alice Tester', 'member')
) AS v (household_id, user_id, display_name, role)
WHERE NOT EXISTS (
    SELECT 1 FROM public.household_members hm
    WHERE hm.household_id = v.household_id AND hm.user_id = v.user_id
);

-- 10 diverse loci across various categories, locations, and states
-- Locus 1: San Francisco coffee shop (food, Alice, personal)
INSERT INTO public.loci (id, user_id, location, location_name, transcription, category, is_shared, is_archived)
VALUES (
    'e0000001-0000-0000-0000-000000000001',
    user1_id,
    ST_SetSRID(ST_MakePoint(-122.4194, 37.7749), 4326)::geography,
    'Blue Bottle Coffee, SF',
    'Amazing pour-over here. Try the single origin Ethiopian.',
    'food',
    false,
    false
)
ON CONFLICT (id) DO NOTHING;

-- Locus 2: Golden Gate Park (outdoor, Alice, personal)
INSERT INTO public.loci (id, user_id, location, location_name, transcription, category, is_shared, is_archived)
VALUES (
    'e0000002-0000-0000-0000-000000000002',
    user1_id,
    ST_SetSRID(ST_MakePoint(-122.4862, 37.7694), 4326)::geography,
    'Golden Gate Park',
    'Beautiful spot near the Japanese Tea Garden. Come back in spring for cherry blossoms.',
    'outdoor',
    false,
    false
)
ON CONFLICT (id) DO NOTHING;

-- Locus 3: Parking garage downtown (parking, Alice, personal)
INSERT INTO public.loci (id, user_id, location, location_name, transcription, category, is_shared, is_archived)
VALUES (
    'e0000003-0000-0000-0000-000000000003',
    user1_id,
    ST_SetSRID(ST_MakePoint(-122.4089, 37.7851), 4326)::geography,
    'Union Square Garage',
    'Level 3, section B. Cheapest parking downtown on weekends.',
    'parking',
    false,
    false
)
ON CONFLICT (id) DO NOTHING;

-- Locus 4: Pharmacy (health, Alice, archived)
INSERT INTO public.loci (id, user_id, location, location_name, transcription, category, is_shared, is_archived)
VALUES (
    'e0000004-0000-0000-0000-000000000004',
    user1_id,
    ST_SetSRID(ST_MakePoint(-122.4233, 37.7620), 4326)::geography,
    'Walgreens Castro',
    'This location has the best wait times for prescriptions. Usually under ten minutes.',
    'health',
    false,
    true
)
ON CONFLICT (id) DO NOTHING;

-- Locus 5: Airport tip (travel, Bob, shared with household)
INSERT INTO public.loci (id, user_id, household_id, location, location_name, transcription, category, is_shared, created_by_name, is_archived)
VALUES (
    'e0000005-0000-0000-0000-000000000005',
    user2_id,
    household_id,
    ST_SetSRID(ST_MakePoint(-122.3790, 37.6213), 4326)::geography,
    'SFO Terminal 2',
    'TSA PreCheck line is on the far left. Global Entry kiosk near gate 25.',
    'travel',
    true,
    'Bob Tester',
    false
)
ON CONFLICT (id) DO NOTHING;

-- Locus 6: Grocery store (shopping, Bob, shared)
INSERT INTO public.loci (id, user_id, household_id, location, location_name, transcription, category, is_shared, created_by_name, is_archived)
VALUES (
    'e0000006-0000-0000-0000-000000000006',
    user2_id,
    household_id,
    ST_SetSRID(ST_MakePoint(-122.4312, 37.7632), 4326)::geography,
    'Trader Joes Castro',
    'Best time to shop is Tuesday mornings. They restock the frozen section on Mondays.',
    'shopping',
    true,
    'Bob Tester',
    false
)
ON CONFLICT (id) DO NOTHING;

-- Locus 7: Warning about a road (warning, Alice, personal)
INSERT INTO public.loci (id, user_id, location, location_name, transcription, category, is_shared, is_archived)
VALUES (
    'e0000007-0000-0000-0000-000000000007',
    user1_id,
    ST_SetSRID(ST_MakePoint(-122.4474, 37.8020), 4326)::geography,
    'Lombard St',
    'Construction on the south side. Detour through Chestnut Street instead.',
    'warning',
    false,
    false
)
ON CONFLICT (id) DO NOTHING;

-- Locus 8: Home reminder (home, Bob, personal)
INSERT INTO public.loci (id, user_id, location, location_name, transcription, category, is_shared, is_archived)
VALUES (
    'e0000008-0000-0000-0000-000000000008',
    user2_id,
    ST_SetSRID(ST_MakePoint(-122.4350, 37.7590), 4326)::geography,
    'Home',
    'Remember to water the plants on the balcony every other day.',
    'home',
    false,
    false
)
ON CONFLICT (id) DO NOTHING;

-- Locus 9: General note at distant location — New York (general, Alice, personal)
INSERT INTO public.loci (id, user_id, location, location_name, transcription, category, is_shared, is_archived)
VALUES (
    'e0000009-0000-0000-0000-000000000009',
    user1_id,
    ST_SetSRID(ST_MakePoint(-73.9857, 40.7484), 4326)::geography,
    'Empire State Building',
    'Get tickets online in advance. The 86th floor deck has the best views.',
    'general',
    false,
    false
)
ON CONFLICT (id) DO NOTHING;

-- Locus 10: Tip at distant location — Portland (tip, Bob, shared)
INSERT INTO public.loci (id, user_id, household_id, location, location_name, transcription, category, is_shared, created_by_name, is_archived)
VALUES (
    'e0000010-0000-0000-0000-000000000010',
    user2_id,
    household_id,
    ST_SetSRID(ST_MakePoint(-122.6765, 45.5231), 4326)::geography,
    'Powell''s Books, Portland',
    'The rare book room is on the third floor. Ask for the staff picks section.',
    'tip',
    true,
    'Bob Tester',
    false
)
ON CONFLICT (id) DO NOTHING;

END $$;
