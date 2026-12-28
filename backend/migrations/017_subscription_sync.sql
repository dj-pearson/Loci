-- Migration: 017_subscription_sync
--
-- US-241: a RevenueCat event says what one purchase did, not which plans a customer
-- still has. The sidecar now asks RevenueCat for that when it matters, and this stores
-- the answer. Also used by POST /api/subscription/refresh.

-- p_checked_at is when the question was asked, so a purchase that arrives by webhook
-- while the answer is on its way is not overwritten. Returns the plan now stored, or
-- NULL when the login has no profile.
CREATE OR REPLACE FUNCTION public.sync_subscription_tier(
    p_auth_id UUID,
    p_tier TEXT,
    p_checked_at TIMESTAMPTZ
)
RETURNS TEXT
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_user public.users;
BEGIN
    IF p_checked_at IS NULL OR p_tier IS NULL OR p_tier NOT IN ('free', 'premium', 'family') THEN
        RAISE EXCEPTION 'a time and a known tier are required' USING ERRCODE = '22023';
    END IF;

    SELECT * INTO v_user FROM public.users WHERE auth_id = p_auth_id FOR UPDATE;
    IF NOT FOUND THEN
        RETURN NULL;
    END IF;
    -- When nothing changes, tier_event_at stays too: moving it would make an event that
    -- is still on its way look stale.
    IF v_user.subscription_tier = p_tier OR p_checked_at < v_user.tier_event_at THEN
        RETURN v_user.subscription_tier;
    END IF;

    UPDATE public.users
    SET subscription_tier = p_tier, tier_event_at = p_checked_at
    WHERE id = v_user.id;
    RETURN p_tier;
END
$$;

REVOKE ALL ON FUNCTION public.sync_subscription_tier(UUID, TEXT, TIMESTAMPTZ)
    FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.sync_subscription_tier(UUID, TEXT, TIMESTAMPTZ) TO service_role;

NOTIFY pgrst, 'reload schema';
