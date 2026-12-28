-- Migration: 018_push_devices
--
-- US-197: users had one token per platform, so a second phone took the pushes away from
-- the first, and signing out on it left none. Tokens now have a table of their own, and
-- each phone adds and removes only itself.

-- The table and the copy of the old columns go in together, once. Copying again on a
-- re-run would bring back a phone that has since signed out with unregister_push_token,
-- because that leaves the old column as it was.
DO $$
BEGIN
    IF to_regclass('public.push_devices') IS NOT NULL THEN
        RETURN;
    END IF;

    CREATE TABLE public.push_devices (
        -- A phone has one token and belongs to whoever is signed in on it.
        token TEXT PRIMARY KEY CHECK (char_length(token) BETWEEN 1 AND 4096),
        user_id UUID NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
        platform TEXT NOT NULL CHECK (platform IN ('ios', 'android')),
        registered_at TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    CREATE INDEX idx_push_devices_user ON public.push_devices (user_id, registered_at DESC);

    INSERT INTO public.push_devices (token, user_id, platform)
    SELECT token, id, platform
    FROM (SELECT apns_token AS token, id, 'ios' AS platform, updated_at FROM public.users
          UNION ALL
          SELECT fcm_token, id, 'android', updated_at FROM public.users) t
    WHERE char_length(token) BETWEEN 1 AND 4096
    ORDER BY updated_at DESC
    ON CONFLICT DO NOTHING;
END
$$;
-- No policies: a token is enough to send to a phone, so clients never read one back.
ALTER TABLE public.push_devices ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.push_devices FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.push_devices TO service_role;

-- ============================================================
-- For clients
-- ============================================================

CREATE OR REPLACE FUNCTION public.register_push_token(p_platform TEXT, p_token TEXT)
RETURNS VOID
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_user_id UUID := public.current_user_id();
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'No profile for this login' USING ERRCODE = 'P0001', HINT = 'profile_missing';
    END IF;
    INSERT INTO public.push_devices AS d (token, user_id, platform, registered_at)
    VALUES (p_token, v_user_id, p_platform, clock_timestamp())
    ON CONFLICT (token) DO UPDATE
    SET user_id = EXCLUDED.user_id, platform = EXCLUDED.platform,
        registered_at = EXCLUDED.registered_at;
    -- Tokens change on a reinstall. Dead ones go at the next send; this bounds the rest.
    DELETE FROM public.push_devices
    WHERE user_id = v_user_id AND token NOT IN (
        SELECT token FROM public.push_devices WHERE user_id = v_user_id
        ORDER BY registered_at DESC LIMIT 10);
END
$$;

CREATE OR REPLACE FUNCTION public.unregister_push_token(p_token TEXT)
RETURNS VOID
LANGUAGE sql
VOLATILE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
    DELETE FROM public.push_devices WHERE token = p_token AND user_id = public.current_user_id()
$$;

REVOKE ALL ON FUNCTION
    public.register_push_token(TEXT, TEXT),
    public.unregister_push_token(TEXT)
    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION
    public.register_push_token(TEXT, TEXT),
    public.unregister_push_token(TEXT)
    TO authenticated, service_role;

-- A client that still writes users.apns_token or users.fcm_token gets what it had: the
-- value it writes is the account's only phone on that platform, and NULL leaves none.
-- Anything looser would keep sending to a phone that signed out this way.
CREATE OR REPLACE FUNCTION public.sync_push_token_column()
RETURNS TRIGGER
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_platform CONSTANT TEXT := TG_ARGV[0];
    v_token CONSTANT TEXT := CASE v_platform WHEN 'ios' THEN NEW.apns_token ELSE NEW.fcm_token END;
BEGIN
    DELETE FROM public.push_devices
    WHERE user_id = NEW.id AND platform = v_platform AND token IS DISTINCT FROM v_token;
    IF v_token <> '' THEN
        INSERT INTO public.push_devices (token, user_id, platform, registered_at)
        VALUES (v_token, NEW.id, v_platform, clock_timestamp())
        ON CONFLICT (token) DO UPDATE
        SET user_id = EXCLUDED.user_id, platform = EXCLUDED.platform,
            registered_at = EXCLUDED.registered_at;
    END IF;
    RETURN NULL;
END
$$;
REVOKE ALL ON FUNCTION public.sync_push_token_column() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS users_50_apns_token ON public.users;
CREATE TRIGGER users_50_apns_token
    AFTER UPDATE OF apns_token ON public.users
    FOR EACH ROW EXECUTE FUNCTION public.sync_push_token_column('ios');
DROP TRIGGER IF EXISTS users_50_fcm_token ON public.users;
CREATE TRIGGER users_50_fcm_token
    AFTER UPDATE OF fcm_token ON public.users
    FOR EACH ROW EXECUTE FUNCTION public.sync_push_token_column('android');

-- ============================================================
-- For the sidecar: every phone of a recipient
-- ============================================================

CREATE OR REPLACE FUNCTION public.push_devices_of(p_user_id UUID)
RETURNS JSONB
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
    SELECT COALESCE(jsonb_agg(jsonb_build_object('platform', platform, 'token', token)
                              ORDER BY registered_at DESC), '[]'::jsonb)
    FROM public.push_devices WHERE user_id = p_user_id
$$;

-- The columns it returns change, which CREATE OR REPLACE does not allow, so the 016
-- version (the one that returns apns_token) is dropped first. Later versions are
-- replaced in place.
DO $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM pg_proc
        WHERE oid = to_regprocedure('public.weekly_digest_batch(timestamptz, uuid, integer, boolean)')
          AND 'apns_token' = ANY (proargnames)
    ) THEN
        DROP FUNCTION public.weekly_digest_batch(TIMESTAMPTZ, UUID, INT, BOOLEAN);
    END IF;
END
$$;
CREATE OR REPLACE FUNCTION public.weekly_digest_batch(
    p_now TIMESTAMPTZ DEFAULT now(),
    p_after UUID DEFAULT NULL,
    p_limit INT DEFAULT 500,
    p_ignore_schedule BOOLEAN DEFAULT false
)
RETURNS TABLE (
    user_id UUID,
    devices JSONB,
    weekly_count BIGINT,
    total_count BIGINT,
    top_location TEXT
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
    WITH zones AS MATERIALIZED (SELECT name FROM pg_timezone_names),
    due AS (
        SELECT u.id, p_now AT TIME ZONE COALESCE(z.name, 'UTC') AS local_now
        FROM public.users u
        LEFT JOIN zones z ON z.name = u.timezone
        WHERE u.digest_enabled
          AND EXISTS (SELECT 1 FROM public.push_devices p WHERE p.user_id = u.id)
          AND (p_after IS NULL OR u.id > p_after)
          AND EXISTS (
              SELECT 1 FROM public.loci l
              WHERE l.user_id = u.id AND l.deleted_at IS NULL
                AND l.created_at >= p_now - INTERVAL '30 days'
          )
    )
    SELECT d.id, public.push_devices_of(d.id), s.weekly, s.total, s.top_location
    FROM due d
    CROSS JOIN LATERAL (
        SELECT count(*) FILTER (WHERE l.created_at >= p_now - INTERVAL '7 days') AS weekly,
               count(*) FILTER (WHERE NOT l.is_archived) AS total,
               mode() WITHIN GROUP (ORDER BY l.location_name)
                   FILTER (WHERE NOT l.is_archived AND l.location_name <> '') AS top_location
        FROM public.loci l
        WHERE l.user_id = d.id AND l.deleted_at IS NULL
    ) s
    WHERE p_ignore_schedule
       OR (EXTRACT(DOW FROM d.local_now) = 0 AND EXTRACT(HOUR FROM d.local_now) = 10)
    ORDER BY d.id
    LIMIT LEAST(GREATEST(p_limit, 1), 1000)
$$;

CREATE OR REPLACE FUNCTION public.claim_share_notification(p_locus_id UUID, p_user_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_locus public.loci;
BEGIN
    SELECT * INTO v_locus FROM public.loci WHERE id = p_locus_id AND deleted_at IS NULL;
    IF NOT FOUND THEN
        RETURN jsonb_build_object('status', 'not_found');
    END IF;
    IF v_locus.user_id <> p_user_id THEN
        RETURN jsonb_build_object('status', 'not_author');
    END IF;
    IF NOT v_locus.is_shared THEN
        RETURN jsonb_build_object('status', 'not_shared');
    END IF;

    INSERT INTO public.share_notifications (locus_id, household_id)
    VALUES (v_locus.id, v_locus.household_id)
    ON CONFLICT DO NOTHING;
    IF NOT FOUND THEN
        RETURN jsonb_build_object('status', 'already_sent');
    END IF;

    RETURN jsonb_build_object(
        'status', 'claimed',
        'author_name', v_locus.created_by_name,
        'recipients', COALESCE((
            SELECT jsonb_agg(jsonb_build_object(
                'user_id', hm.user_id, 'devices', public.push_devices_of(hm.user_id)))
            FROM public.household_members hm
            WHERE hm.household_id = v_locus.household_id
              AND hm.user_id <> p_user_id
              AND EXISTS (SELECT 1 FROM public.push_devices p WHERE p.user_id = hm.user_id)
        ), '[]'::jsonb)
    );
END
$$;

REVOKE ALL ON FUNCTION
    public.push_devices_of(UUID),
    public.weekly_digest_batch(TIMESTAMPTZ, UUID, INT, BOOLEAN)
    FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION
    public.push_devices_of(UUID),
    public.weekly_digest_batch(TIMESTAMPTZ, UUID, INT, BOOLEAN)
    TO service_role;

NOTIFY pgrst, 'reload schema';
