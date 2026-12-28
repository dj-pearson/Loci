-- Migration: 012_least_privilege
--
-- US-231, US-232: the API roles had whatever the platform's default privileges
-- gave them, and RLS alone decided what they could change. RLS filters rows, not
-- columns or functions, so server-owned columns and SECURITY DEFINER functions
-- were open to every client. From here on every privilege of anon and
-- authenticated is granted by name in a migration.

-- ============================================================
-- Default privileges
-- ============================================================

-- Without IN SCHEMA on purpose: the built-in EXECUTE grant to PUBLIC is a global
-- default, and a schema-scoped REVOKE cannot remove it. This applies to functions
-- created later by the role running the migrations.
ALTER DEFAULT PRIVILEGES REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;

ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON TABLES FROM anon, authenticated;
ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON SEQUENCES FROM anon, authenticated;
ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE EXECUTE ON FUNCTIONS FROM anon, authenticated;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON TABLES TO service_role;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON SEQUENCES TO service_role;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT EXECUTE ON FUNCTIONS TO service_role;

-- GoTrue and storage-api may migrate their own schemas under this same role and
-- rely on the normal PUBLIC grant for helpers such as storage.foldername().
DO $$
DECLARE
    s TEXT;
BEGIN
    FOR s IN SELECT nspname FROM pg_namespace WHERE nspname IN ('auth', 'storage', 'extensions') LOOP
        EXECUTE format('ALTER DEFAULT PRIVILEGES IN SCHEMA %I GRANT EXECUTE ON FUNCTIONS TO PUBLIC', s);
    END LOOP;
END
$$;

-- ============================================================
-- Tables
-- ============================================================

GRANT USAGE ON SCHEMA public TO anon, authenticated, service_role;

REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon, authenticated;
GRANT ALL ON
    public.users, public.loci, public.households, public.household_members, public.login_attempts
    TO service_role;

GRANT SELECT ON public.users, public.loci, public.households, public.household_members
    TO authenticated;

GRANT UPDATE (display_name, apns_token, fcm_token) ON public.users TO authenticated;
-- No DELETE on loci: deletes are soft (013), otherwise other devices never learn.
GRANT INSERT, UPDATE ON public.loci TO authenticated;
-- Invite columns belong to the edge routes; households and memberships are created
-- by the functions in 014.
GRANT UPDATE (name), DELETE ON public.households TO authenticated;
GRANT DELETE ON public.household_members TO authenticated;

DROP POLICY IF EXISTS loci_delete_own ON public.loci;
DROP POLICY IF EXISTS households_insert ON public.households;
DROP POLICY IF EXISTS household_members_insert ON public.household_members;

-- Policies default to PUBLIC, so an anon request would evaluate current_user_id().
ALTER POLICY users_select_own ON public.users TO authenticated;
ALTER POLICY users_update_own ON public.users TO authenticated;
ALTER POLICY storage_audio_insert ON storage.objects TO authenticated;
ALTER POLICY storage_audio_select_own ON storage.objects TO authenticated;
ALTER POLICY storage_audio_select_shared ON storage.objects TO authenticated;
ALTER POLICY storage_audio_delete_own ON storage.objects TO authenticated;
ALTER POLICY storage_audio_update_own ON storage.objects TO authenticated;

-- ============================================================
-- Functions from 001-010
-- ============================================================

ALTER FUNCTION public.current_user_id() SET search_path = public, pg_temp;
ALTER FUNCTION public.handle_new_user() SET search_path = public, pg_temp;
ALTER FUNCTION public.check_loci_tier_limit() SET search_path = public, pg_temp;
ALTER FUNCTION public.cleanup_login_attempts(INT) SET search_path = public, pg_temp;

REVOKE ALL ON FUNCTION
    public.handle_new_user(),
    public.check_loci_tier_limit(),
    public.cleanup_login_attempts(INT)
    FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION
    public.cleanup_login_attempts(INT)
    TO service_role;

REVOKE ALL ON FUNCTION
    public.current_user_id(),
    public.current_user_household_ids(),
    public.current_user_owned_household_ids()
    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION
    public.current_user_id(),
    public.current_user_household_ids(),
    public.current_user_owned_household_ids()
    TO authenticated, service_role;

-- 014 and 016 drop these, so a re-run after them skips what is no longer there.
DO $$
DECLARE
    f REGPROCEDURE;
BEGIN
    FOR f IN
        SELECT p FROM unnest(ARRAY[
            to_regprocedure('public.nearby_loci(uuid, double precision, double precision, double precision)'),
            to_regprocedure('public.loci_clusters(uuid, integer, double precision)'),
            to_regprocedure('public.check_auth_lockout(text, inet, integer, integer, integer, integer)'),
            to_regprocedure('public.record_login_attempt(text, inet, boolean, text, text)')
        ]) AS p
        WHERE p IS NOT NULL
    LOOP
        EXECUTE format('ALTER FUNCTION %s SET search_path = public, pg_temp', f);
        EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', f);
        EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO service_role', f);
    END LOOP;

    f := to_regprocedure('public.current_user_household_peer_ids()');
    IF f IS NOT NULL THEN
        EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
        EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated, service_role', f);
    END IF;
END
$$;

-- ============================================================
-- users: server-owned columns
-- ============================================================

-- Second line behind the column grant, in case a platform default re-grants
-- table-wide UPDATE. SECURITY INVOKER is required: current_user must be the role
-- PostgREST switched into, not the function owner.
CREATE OR REPLACE FUNCTION public.guard_user_columns()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
BEGIN
    IF current_user IN ('anon', 'authenticated')
        AND (NEW.id, NEW.auth_id, NEW.subscription_tier, NEW.created_at)
            IS DISTINCT FROM (OLD.id, OLD.auth_id, OLD.subscription_tier, OLD.created_at)
    THEN
        RAISE EXCEPTION 'id, auth_id, subscription_tier and created_at are set by the server'
            USING ERRCODE = '42501';
    END IF;
    NEW.updated_at := clock_timestamp();
    RETURN NEW;
END
$$;
REVOKE ALL ON FUNCTION public.guard_user_columns() FROM PUBLIC;

DROP TRIGGER IF EXISTS users_10_guard ON public.users;
CREATE TRIGGER users_10_guard
    BEFORE UPDATE ON public.users
    FOR EACH ROW EXECUTE FUNCTION public.guard_user_columns();

-- ============================================================
-- Value checks (loci.category is in 013)
-- ============================================================

-- Each repair runs once, together with the constraint that keeps it repaired. On a
-- re-run the constraint is there and the rows are left alone.
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conrelid = 'public.users'::regclass AND conname = 'users_subscription_tier_check'
    ) THEN
        UPDATE public.users
        SET subscription_tier = CASE
            WHEN lower(trim(subscription_tier)) IN ('free', 'premium', 'family')
                THEN lower(trim(subscription_tier))
            ELSE 'free'
        END
        WHERE subscription_tier NOT IN ('free', 'premium', 'family');

        ALTER TABLE public.users
            ADD CONSTRAINT users_subscription_tier_check
            CHECK (subscription_tier IN ('free', 'premium', 'family'));
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conrelid = 'public.household_members'::regclass
          AND conname = 'household_members_role_check'
    ) THEN
        -- The role column was client-writable, so take ownership from households.
        UPDATE public.household_members hm
        SET role = CASE WHEN h.owner_id = hm.user_id THEN 'owner' ELSE 'member' END
        FROM public.households h
        WHERE h.id = hm.household_id
          AND hm.role IS DISTINCT FROM CASE WHEN h.owner_id = hm.user_id THEN 'owner' ELSE 'member' END;

        ALTER TABLE public.household_members
            ADD CONSTRAINT household_members_role_check
            CHECK (role IN ('owner', 'member'));
    END IF;
END
$$;
