-- Migration: 021_household_invites
--
-- 012 granted SELECT on all of households to authenticated, so every member could read
-- the invite code and hand it on. Codes move to a table clients cannot read. The apps
-- still ask for `invite_code` and `invite_expires_at` on households, so both stay
-- available there as PostgREST computed fields that answer only to the owner.

CREATE TABLE IF NOT EXISTS public.household_invites (
    household_id UUID PRIMARY KEY REFERENCES public.households(id) ON DELETE CASCADE,
    code TEXT NOT NULL UNIQUE CHECK (char_length(code) BETWEEN 1 AND 32),
    -- NULL reads as expired, as invite_expires_at did.
    expires_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
-- No policies: the edge routes use the service role, and owners read through the
-- functions below.
ALTER TABLE public.household_invites ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.household_invites FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.household_invites TO service_role;

-- The copy and the drop happen together, and only while households still has the old
-- columns. Once they are gone the codes live in household_invites alone, and a re-run
-- has nothing to copy and nothing to drop.
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 'households'
          AND column_name = 'invite_code'
    ) THEN
        RETURN;
    END IF;

    INSERT INTO public.household_invites (household_id, code, expires_at)
    SELECT id, invite_code, invite_expires_at
    FROM public.households
    WHERE invite_code IS NOT NULL;

    ALTER TABLE public.households DROP COLUMN invite_code, DROP COLUMN invite_expires_at;
END
$$;

-- ============================================================
-- What the owner sees on households
-- ============================================================

-- A client can pass any row it likes, so ownership is looked up, never read from `h`.
CREATE OR REPLACE FUNCTION public.invite_code(h public.households)
RETURNS TEXT
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
    SELECT i.code
    FROM public.household_invites i
    JOIN public.households o ON o.id = i.household_id
    WHERE i.household_id = h.id AND o.owner_id = public.current_user_id()
$$;

CREATE OR REPLACE FUNCTION public.invite_expires_at(h public.households)
RETURNS TIMESTAMPTZ
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
    SELECT i.expires_at
    FROM public.household_invites i
    JOIN public.households o ON o.id = i.household_id
    WHERE i.household_id = h.id AND o.owner_id = public.current_user_id()
$$;

REVOKE ALL ON FUNCTION
    public.invite_code(public.households),
    public.invite_expires_at(public.households)
    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION
    public.invite_code(public.households),
    public.invite_expires_at(public.households)
    TO authenticated, service_role;

-- ============================================================
-- Accepting reads the new table
-- ============================================================

-- As in 014, with the code looked up in household_invites.
CREATE OR REPLACE FUNCTION public.accept_household_invite(p_code TEXT, p_user_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_household public.households;
    v_expires_at TIMESTAMPTZ;
    v_display_name TEXT;
    v_role TEXT;
BEGIN
    SELECT display_name INTO v_display_name FROM public.users WHERE id = p_user_id;
    IF NOT FOUND THEN
        RETURN jsonb_build_object('status', 'profile_missing');
    END IF;

    -- User lock first, then the household row, in every path that takes both.
    PERFORM pg_advisory_xact_lock(hashtextextended('household:' || p_user_id::text, 0));
    SELECT h.* INTO v_household
    FROM public.households h
    JOIN public.household_invites i ON i.household_id = h.id
    WHERE i.code = upper(trim(p_code))
    FOR UPDATE OF h;
    IF NOT FOUND THEN
        RETURN jsonb_build_object('status', 'invalid_code');
    END IF;
    SELECT expires_at INTO v_expires_at
    FROM public.household_invites WHERE household_id = v_household.id;

    SELECT role INTO v_role
    FROM public.household_members
    WHERE household_id = v_household.id AND user_id = p_user_id;

    IF v_role IS NULL THEN
        IF v_expires_at IS NULL OR v_expires_at <= now() THEN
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
REVOKE ALL ON FUNCTION public.accept_household_invite(TEXT, UUID) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.accept_household_invite(TEXT, UUID) TO service_role;

NOTIFY pgrst, 'reload schema';
