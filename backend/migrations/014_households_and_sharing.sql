-- Migration: 014_households_and_sharing
--
-- US-233, US-234, US-235: households are created and joined only through functions
-- that check tier, capacity and consent; a note can be shared only with a household
-- its author belongs to; and sharing ends when membership does.

-- ============================================================
-- Existing rows
-- ============================================================

-- Runs once, with the name check that marks it done. On a re-run the triggers below
-- already keep sharing in step with membership, and the rows are left alone.
DO $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conrelid = 'public.households'::regclass AND conname = 'households_name_check'
    ) THEN
        RETURN;
    END IF;

    -- Notes shared with a household their author is not in.
    UPDATE public.loci l
    SET household_id = NULL, is_shared = false
    WHERE l.household_id IS NOT NULL
      AND NOT EXISTS (
          SELECT 1 FROM public.household_members hm
          WHERE hm.household_id = l.household_id AND hm.user_id = l.user_id
      );

    UPDATE public.households
    SET name = COALESCE(NULLIF(left(trim(name), 50), ''), 'Household')
    WHERE name IS DISTINCT FROM COALESCE(NULLIF(left(trim(name), 50), ''), 'Household');

    ALTER TABLE public.households
        ADD CONSTRAINT households_name_check
        CHECK (char_length(name) <= 50 AND char_length(trim(name)) >= 1);
END
$$;

CREATE INDEX IF NOT EXISTS idx_households_owner_id ON public.households (owner_id);

-- ============================================================
-- Policies
-- ============================================================

-- (SELECT f()) is evaluated once per query instead of once per row.
DROP POLICY IF EXISTS loci_select_own ON public.loci;
CREATE POLICY loci_select_own ON public.loci
    FOR SELECT TO authenticated
    USING (user_id = (SELECT public.current_user_id()));

DROP POLICY IF EXISTS loci_select_shared ON public.loci;
CREATE POLICY loci_select_shared ON public.loci
    FOR SELECT TO authenticated
    USING (is_shared AND household_id IN (SELECT public.current_user_household_ids()));

DROP POLICY IF EXISTS loci_insert_own ON public.loci;
CREATE POLICY loci_insert_own ON public.loci
    FOR INSERT TO authenticated
    WITH CHECK (
        user_id = (SELECT public.current_user_id())
        AND (household_id IS NULL
             OR household_id IN (SELECT public.current_user_household_ids()))
    );

DROP POLICY IF EXISTS loci_update_own ON public.loci;
CREATE POLICY loci_update_own ON public.loci
    FOR UPDATE TO authenticated
    USING (user_id = (SELECT public.current_user_id()))
    WITH CHECK (
        user_id = (SELECT public.current_user_id())
        AND (household_id IS NULL
             OR household_id IN (SELECT public.current_user_household_ids()))
    );

DROP POLICY IF EXISTS households_select_member ON public.households;
CREATE POLICY households_select_member ON public.households
    FOR SELECT TO authenticated
    USING (
        owner_id = (SELECT public.current_user_id())
        OR id IN (SELECT public.current_user_household_ids())
    );
ALTER POLICY households_update_owner ON public.households TO authenticated;
ALTER POLICY households_delete_owner ON public.households TO authenticated;

ALTER POLICY household_members_select ON public.household_members TO authenticated;

-- The owner's own row is excluded: removing it would leave a household nobody can
-- manage. An owner deletes the household.
DROP POLICY IF EXISTS household_members_delete ON public.household_members;
CREATE POLICY household_members_delete ON public.household_members
    FOR DELETE TO authenticated
    USING (
        role <> 'owner'
        AND (
            user_id = (SELECT public.current_user_id())
            OR household_id IN (SELECT public.current_user_owned_household_ids())
        )
    );

-- ============================================================
-- Shared audio follows the shared note
-- ============================================================

-- The policy in 010 looked up co-members through public.users under the caller's own
-- RLS, so shared audio was never readable; it also never looked at is_shared.
--
-- Object names are chosen by clients. Anything that is not <uuid>/<uuid>.m4a is
-- not a note's recording. Older iOS builds wrote the file name in uppercase.
CREATE OR REPLACE FUNCTION public.can_read_shared_audio(p_name TEXT)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
    SELECT CASE
        WHEN lower(p_name) ~ '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}/[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}[.]m4a$'
        THEN EXISTS (
            SELECT 1
            FROM public.loci l
            WHERE l.id = split_part(split_part(p_name, '/', 2), '.', 1)::uuid
              AND l.user_id = split_part(p_name, '/', 1)::uuid
              AND l.is_shared
              AND l.deleted_at IS NULL
              AND l.household_id IN (SELECT public.current_user_household_ids())
        )
        ELSE false
    END
$$;
REVOKE ALL ON FUNCTION public.can_read_shared_audio(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.can_read_shared_audio(TEXT) TO authenticated, service_role;

DROP POLICY IF EXISTS storage_audio_select_shared ON storage.objects;
CREATE POLICY storage_audio_select_shared ON storage.objects
    FOR SELECT TO authenticated
    USING (bucket_id = 'loci-audio' AND public.can_read_shared_audio(name));

DROP FUNCTION IF EXISTS public.current_user_household_peer_ids();

-- ============================================================
-- Member cap
-- ============================================================

CREATE OR REPLACE FUNCTION public.enforce_household_member_cap()
RETURNS TRIGGER
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    PERFORM 1 FROM public.households WHERE id = NEW.household_id FOR UPDATE;
    IF (SELECT count(*) FROM public.household_members
        WHERE household_id = NEW.household_id) >= 6 THEN
        RAISE EXCEPTION 'A household has at most 6 members'
            USING ERRCODE = 'P0001', HINT = 'full';
    END IF;
    RETURN NEW;
END
$$;
REVOKE ALL ON FUNCTION public.enforce_household_member_cap() FROM PUBLIC;

DROP TRIGGER IF EXISTS household_members_cap ON public.household_members;
CREATE TRIGGER household_members_cap
    BEFORE INSERT ON public.household_members
    FOR EACH ROW EXECUTE FUNCTION public.enforce_household_member_cap();

-- ============================================================
-- Sharing ends with membership
-- ============================================================

CREATE OR REPLACE FUNCTION public.unshare_loci_of_former_member()
RETURNS TRIGGER
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    UPDATE public.loci
    SET household_id = NULL, is_shared = false
    WHERE user_id = OLD.user_id AND household_id = OLD.household_id;
    RETURN NULL;
END
$$;
REVOKE ALL ON FUNCTION public.unshare_loci_of_former_member() FROM PUBLIC;

DROP TRIGGER IF EXISTS household_members_unshare ON public.household_members;
CREATE TRIGGER household_members_unshare
    AFTER DELETE ON public.household_members
    FOR EACH ROW EXECUTE FUNCTION public.unshare_loci_of_former_member();

-- Runs before the delete: the foreign key's SET NULL on its own would leave
-- is_shared true and fail loci_shared_needs_household_check.
CREATE OR REPLACE FUNCTION public.unshare_loci_of_household()
RETURNS TRIGGER
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    UPDATE public.loci
    SET household_id = NULL, is_shared = false
    WHERE household_id = OLD.id;
    RETURN OLD;
END
$$;
REVOKE ALL ON FUNCTION public.unshare_loci_of_household() FROM PUBLIC;

DROP TRIGGER IF EXISTS households_unshare ON public.households;
CREATE TRIGGER households_unshare
    BEFORE DELETE ON public.households
    FOR EACH ROW EXECUTE FUNCTION public.unshare_loci_of_household();

-- ============================================================
-- Create and join
-- ============================================================

-- One household per user is enforced here, under a per-user lock, and not by a
-- unique constraint: rows from before this migration may hold several memberships.
CREATE OR REPLACE FUNCTION public.create_household(p_name TEXT)
RETURNS public.households
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_user public.users;
    v_household public.households;
    v_name TEXT := trim(COALESCE(p_name, ''));
BEGIN
    SELECT * INTO v_user FROM public.users WHERE auth_id = auth.uid();
    IF NOT FOUND THEN
        RAISE EXCEPTION 'No profile for this account' USING HINT = 'profile_missing';
    END IF;
    IF v_user.subscription_tier <> 'family' THEN
        RAISE EXCEPTION 'Creating a household needs the Family plan' USING HINT = 'family_required';
    END IF;
    IF char_length(v_name) NOT BETWEEN 1 AND 50 THEN
        RAISE EXCEPTION 'Household name must be 1 to 50 characters' USING HINT = 'invalid_name';
    END IF;

    PERFORM pg_advisory_xact_lock(hashtextextended('household:' || v_user.id::text, 0));
    IF EXISTS (SELECT 1 FROM public.households WHERE owner_id = v_user.id)
        OR EXISTS (SELECT 1 FROM public.household_members WHERE user_id = v_user.id) THEN
        RAISE EXCEPTION 'You already belong to a household' USING HINT = 'already_in_household';
    END IF;

    INSERT INTO public.households (name, owner_id)
    VALUES (v_name, v_user.id)
    RETURNING * INTO v_household;

    INSERT INTO public.household_members (household_id, user_id, display_name, role)
    VALUES (v_household.id, v_user.id, COALESCE(v_user.display_name, 'User'), 'owner');

    RETURN v_household;
END
$$;
REVOKE ALL ON FUNCTION public.create_household(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.create_household(TEXT) TO authenticated;

-- Called by the edge route with the user id it took from a verified JWT, so it is
-- never executable by a client, which could pass someone else's id.
CREATE OR REPLACE FUNCTION public.accept_household_invite(p_code TEXT, p_user_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_household public.households;
    v_display_name TEXT;
    v_role TEXT;
BEGIN
    SELECT display_name INTO v_display_name FROM public.users WHERE id = p_user_id;
    IF NOT FOUND THEN
        RETURN jsonb_build_object('status', 'profile_missing');
    END IF;

    -- User lock first, then the household row, in every path that takes both.
    PERFORM pg_advisory_xact_lock(hashtextextended('household:' || p_user_id::text, 0));
    SELECT * INTO v_household
    FROM public.households
    WHERE invite_code = upper(trim(p_code))
    FOR UPDATE;
    IF NOT FOUND THEN
        RETURN jsonb_build_object('status', 'invalid_code');
    END IF;

    SELECT role INTO v_role
    FROM public.household_members
    WHERE household_id = v_household.id AND user_id = p_user_id;

    IF v_role IS NULL THEN
        IF v_household.invite_expires_at IS NULL OR v_household.invite_expires_at <= now() THEN
            RETURN jsonb_build_object('status', 'expired');
        END IF;
        IF EXISTS (SELECT 1 FROM public.household_members WHERE user_id = p_user_id)
            OR EXISTS (SELECT 1 FROM public.households WHERE owner_id = p_user_id) THEN
            RETURN jsonb_build_object('status', 'already_in_household');
        END IF;
        IF NOT EXISTS (SELECT 1 FROM public.users
                       WHERE id = v_household.owner_id AND subscription_tier = 'family') THEN
            RETURN jsonb_build_object('status', 'owner_plan_inactive');
        END IF;
        IF (SELECT count(*) FROM public.household_members
            WHERE household_id = v_household.id) >= 6 THEN
            RETURN jsonb_build_object('status', 'full');
        END IF;

        v_role := 'member';
        INSERT INTO public.household_members (household_id, user_id, display_name, role)
        VALUES (v_household.id, p_user_id, COALESCE(v_display_name, 'User'), v_role);
    END IF;

    RETURN jsonb_build_object(
        'status', 'ok',
        'household_id', v_household.id,
        'household_name', v_household.name,
        'role', v_role
    );
END
$$;
REVOKE ALL ON FUNCTION public.accept_household_invite(TEXT, UUID) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.accept_household_invite(TEXT, UUID) TO service_role;
