-- Migration: 016_server_jobs
--
-- Database half of the sidecar's work: RevenueCat events, the weekly digest,
-- share notifications, sign-in lockout and the deleted-note purge. Everything here
-- is service_role only. Signatures are listed in docs/API_CONTRACT.md section 8.

-- ============================================================
-- Retired functions
-- ============================================================

-- V1 selects and summarizes on the device (US-243, US-247), and lockout moved into
-- GoTrue's password hook below (US-249).
DROP FUNCTION IF EXISTS public.nearby_loci(UUID, DOUBLE PRECISION, DOUBLE PRECISION, DOUBLE PRECISION);
DROP FUNCTION IF EXISTS public.loci_clusters(UUID, INTEGER, DOUBLE PRECISION);
DROP FUNCTION IF EXISTS public.check_auth_lockout(TEXT, INET, INT, INT, INT, INT);
DROP FUNCTION IF EXISTS public.record_login_attempt(TEXT, INET, BOOLEAN, TEXT, TEXT);

CREATE OR REPLACE FUNCTION public.health_check_ping()
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SET search_path = public, pg_temp
AS $$ SELECT true $$;

-- ============================================================
-- Subscription events (US-241)
-- ============================================================

ALTER TABLE public.users
    ADD COLUMN IF NOT EXISTS tier_event_at TIMESTAMPTZ,
    ADD COLUMN IF NOT EXISTS digest_enabled BOOLEAN NOT NULL DEFAULT true,
    ADD COLUMN IF NOT EXISTS timezone TEXT;
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conrelid = 'public.users'::regclass AND conname = 'users_timezone_check'
    ) THEN
        ALTER TABLE public.users
            ADD CONSTRAINT users_timezone_check CHECK (char_length(timezone) <= 64);
    END IF;
END
$$;

GRANT UPDATE (digest_enabled, timezone) ON public.users TO authenticated;

CREATE TABLE IF NOT EXISTS public.revenuecat_events (
    event_id TEXT PRIMARY KEY,
    type TEXT NOT NULL,
    user_id UUID NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
    event_timestamp TIMESTAMPTZ NOT NULL,
    received_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_revenuecat_events_user_id ON public.revenuecat_events (user_id);
ALTER TABLE public.revenuecat_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.revenuecat_events FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.revenuecat_events TO service_role;

-- Events are ordered by their own timestamp and never dropped for age: RevenueCat
-- retries for over an hour after an outage. An unmatched event is not recorded, so
-- a later redelivery can still apply.
CREATE OR REPLACE FUNCTION public.apply_revenuecat_event(
    p_event_id TEXT,
    p_type TEXT,
    p_app_user_ids UUID[],
    p_tier TEXT,
    p_event_timestamp_ms BIGINT
)
RETURNS JSONB
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_user public.users;
    v_at TIMESTAMPTZ := to_timestamp(p_event_timestamp_ms / 1000.0);
BEGIN
    IF p_event_id IS NULL OR v_at IS NULL OR p_tier IS NULL
        OR p_tier NOT IN ('free', 'premium', 'family') THEN
        RAISE EXCEPTION 'event id, timestamp and a known tier are required' USING ERRCODE = '22023';
    END IF;

    SELECT u.* INTO v_user
    FROM public.users u
    WHERE u.auth_id = ANY (p_app_user_ids)
    ORDER BY array_position(p_app_user_ids, u.auth_id)
    LIMIT 1
    FOR UPDATE;
    IF NOT FOUND THEN
        RETURN jsonb_build_object('status', 'unmatched', 'user_id', NULL);
    END IF;

    INSERT INTO public.revenuecat_events (event_id, type, user_id, event_timestamp)
    VALUES (p_event_id, p_type, v_user.id, v_at)
    ON CONFLICT (event_id) DO NOTHING;
    IF NOT FOUND THEN
        RETURN jsonb_build_object('status', 'duplicate', 'user_id', v_user.id);
    END IF;

    IF v_at < v_user.tier_event_at THEN
        RETURN jsonb_build_object('status', 'stale', 'user_id', v_user.id);
    END IF;

    UPDATE public.users SET subscription_tier = p_tier, tier_event_at = v_at WHERE id = v_user.id;
    RETURN jsonb_build_object('status', 'applied', 'user_id', v_user.id);
END
$$;

CREATE OR REPLACE FUNCTION public.apply_revenuecat_transfer(
    p_event_id TEXT,
    p_from UUID[],
    p_to UUID[],
    p_event_timestamp_ms BIGINT
)
RETURNS JSONB
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_to public.users;
    v_anchor UUID;
    v_tier TEXT;
    v_at TIMESTAMPTZ := to_timestamp(p_event_timestamp_ms / 1000.0);
BEGIN
    IF p_event_id IS NULL OR v_at IS NULL THEN
        RAISE EXCEPTION 'event id and timestamp are required' USING ERRCODE = '22023';
    END IF;

    -- Lock both sides in one fixed order so opposite transfers cannot deadlock.
    PERFORM 1 FROM public.users
    WHERE auth_id = ANY (p_from || p_to)
    ORDER BY id
    FOR UPDATE;

    SELECT u.* INTO v_to
    FROM public.users u
    WHERE u.auth_id = ANY (p_to)
    ORDER BY array_position(p_to, u.auth_id)
    LIMIT 1;

    -- The source loses its tier even when the target has no profile here.
    v_anchor := COALESCE(v_to.id, (
        SELECT u.id FROM public.users u
        WHERE u.auth_id = ANY (p_from)
        ORDER BY array_position(p_from, u.auth_id)
        LIMIT 1
    ));
    IF v_anchor IS NULL THEN
        RETURN jsonb_build_object('status', 'unmatched', 'user_id', NULL);
    END IF;

    INSERT INTO public.revenuecat_events (event_id, type, user_id, event_timestamp)
    VALUES (p_event_id, 'TRANSFER', v_anchor, v_at)
    ON CONFLICT (event_id) DO NOTHING;
    IF NOT FOUND THEN
        RETURN jsonb_build_object('status', 'duplicate', 'user_id', v_anchor);
    END IF;

    SELECT u.subscription_tier INTO v_tier
    FROM public.users u
    WHERE u.auth_id = ANY (p_from) AND u.id IS DISTINCT FROM v_to.id
      AND (u.tier_event_at IS NULL OR u.tier_event_at <= v_at)
    ORDER BY array_position(ARRAY['family', 'premium', 'free'], u.subscription_tier)
    LIMIT 1;

    UPDATE public.users u
    SET subscription_tier = 'free', tier_event_at = v_at
    WHERE u.auth_id = ANY (p_from) AND u.id IS DISTINCT FROM v_to.id
      AND (u.tier_event_at IS NULL OR u.tier_event_at <= v_at);

    IF v_at < v_to.tier_event_at THEN
        RETURN jsonb_build_object('status', 'stale', 'user_id', v_to.id);
    END IF;

    -- With no source tier to move, leave the target alone; its next renewal event
    -- states the tier.
    IF v_tier IN ('premium', 'family') AND v_to.subscription_tier <> 'family' THEN
        UPDATE public.users
        SET subscription_tier = v_tier, tier_event_at = v_at
        WHERE id = v_to.id;
    END IF;
    RETURN jsonb_build_object('status', 'applied', 'user_id', v_anchor);
END
$$;

-- tier_event_at is server-owned like the tier it orders.
CREATE OR REPLACE FUNCTION public.guard_user_columns()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
BEGIN
    IF current_user IN ('anon', 'authenticated')
        AND (NEW.id, NEW.auth_id, NEW.subscription_tier, NEW.created_at, NEW.tier_event_at)
            IS DISTINCT FROM
            (OLD.id, OLD.auth_id, OLD.subscription_tier, OLD.created_at, OLD.tier_event_at)
    THEN
        RAISE EXCEPTION 'id, auth_id, subscription_tier, tier_event_at and created_at are set by the server'
            USING ERRCODE = '42501';
    END IF;
    NEW.updated_at := clock_timestamp();
    RETURN NEW;
END
$$;

-- ============================================================
-- Weekly digest (US-245)
-- ============================================================

-- 018 changes the columns this returns, which CREATE OR REPLACE cannot undo. It is
-- created only when missing, so a re-run keeps whichever version is in place.
DO $do$
BEGIN
    IF to_regprocedure('public.weekly_digest_batch(timestamptz, uuid, integer, boolean)') IS NULL THEN
        EXECUTE $ddl$
CREATE FUNCTION public.weekly_digest_batch(
    p_now TIMESTAMPTZ DEFAULT now(),
    p_after UUID DEFAULT NULL,
    p_limit INT DEFAULT 500,
    p_ignore_schedule BOOLEAN DEFAULT false
)
RETURNS TABLE (
    user_id UUID,
    apns_token TEXT,
    fcm_token TEXT,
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
        SELECT u.id, u.apns_token, u.fcm_token,
               p_now AT TIME ZONE COALESCE(z.name, 'UTC') AS local_now
        FROM public.users u
        LEFT JOIN zones z ON z.name = u.timezone
        WHERE u.digest_enabled
          AND (u.apns_token IS NOT NULL OR u.fcm_token IS NOT NULL)
          AND (p_after IS NULL OR u.id > p_after)
          AND EXISTS (
              SELECT 1 FROM public.loci l
              WHERE l.user_id = u.id AND l.deleted_at IS NULL
                AND l.created_at >= p_now - INTERVAL '30 days'
          )
    )
    SELECT d.id, d.apns_token, d.fcm_token, s.weekly, s.total, s.top_location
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
$$
        $ddl$;
    END IF;
END
$do$;

-- ============================================================
-- Share notifications (US-245)
-- ============================================================

CREATE TABLE IF NOT EXISTS public.share_notifications (
    locus_id UUID NOT NULL REFERENCES public.loci(id) ON DELETE CASCADE,
    household_id UUID NOT NULL,
    claimed_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (locus_id, household_id)
);
ALTER TABLE public.share_notifications ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.share_notifications FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.share_notifications TO service_role;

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
                'user_id', u.id, 'apns_token', u.apns_token, 'fcm_token', u.fcm_token))
            FROM public.household_members hm
            JOIN public.users u ON u.id = hm.user_id
            WHERE hm.household_id = v_locus.household_id
              AND hm.user_id <> p_user_id
              AND (u.apns_token IS NOT NULL OR u.fcm_token IS NOT NULL)
        ), '[]'::jsonb)
    );
END
$$;

-- ============================================================
-- Deleted-note purge (US-237)
-- ============================================================

-- The object has to go before the row does, because the row is what names it. The
-- sidecar lists, removes from storage, then passes back the ids that worked.
CREATE OR REPLACE FUNCTION public.expired_deleted_loci(
    p_retention_days INT DEFAULT 30,
    p_limit INT DEFAULT 500
)
RETURNS TABLE (id UUID, user_id UUID, audio_paths TEXT[])
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
    SELECT l.id, l.user_id, ARRAY(
        SELECT o.name FROM storage.objects o
        WHERE o.bucket_id = 'loci-audio'
          AND o.name IN (l.user_id::text || '/' || l.id::text || '.m4a',
                         l.user_id::text || '/' || upper(l.id::text) || '.m4a')
    )
    FROM public.loci l
    WHERE l.deleted_at < now() - make_interval(days => GREATEST(p_retention_days, 1))
    ORDER BY l.deleted_at
    LIMIT LEAST(GREATEST(p_limit, 1), 1000)
$$;

CREATE OR REPLACE FUNCTION public.purge_deleted_loci(
    p_ids UUID[],
    p_retention_days INT DEFAULT 30
)
RETURNS INT
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_deleted INT;
BEGIN
    -- Re-check the age: a note can be restored between the listing and this call.
    DELETE FROM public.loci
    WHERE id = ANY (p_ids)
      AND deleted_at < now() - make_interval(days => GREATEST(p_retention_days, 1));
    GET DIAGNOSTICS v_deleted = ROW_COUNT;
    RETURN v_deleted;
END
$$;

-- ============================================================
-- Sign-in lockout (US-249)
-- ============================================================

-- GoTrue's hook passes only the user id, so attempts are keyed on that. The foreign
-- key also clears them when the account is deleted.
ALTER TABLE public.login_attempts
    ADD COLUMN IF NOT EXISTS user_id UUID REFERENCES auth.users(id) ON DELETE CASCADE,
    ALTER COLUMN email DROP NOT NULL,
    ALTER COLUMN ip_address DROP NOT NULL;
CREATE INDEX IF NOT EXISTS idx_login_attempts_user_time
    ON public.login_attempts (user_id, attempted_at DESC);

-- Attempts made while locked are neither counted nor honoured, so whoever is
-- guessing cannot hold the real owner out for longer than the window.
CREATE OR REPLACE FUNCTION public.hook_password_attempt(event JSONB)
RETURNS JSONB
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_user_id UUID := (event->>'user_id')::uuid;
    v_failures INT;
    v_reject CONSTANT JSONB := jsonb_build_object(
        'decision', 'reject',
        'message', 'Too many failed sign-in attempts. Try again in 15 minutes.',
        'should_logout_user', false
    );
BEGIN
    IF v_user_id IS NULL THEN
        RETURN jsonb_build_object('decision', 'continue');
    END IF;

    PERFORM pg_advisory_xact_lock(hashtextextended('login:' || v_user_id::text, 0));
    SELECT count(*) INTO v_failures
    FROM public.login_attempts
    WHERE user_id = v_user_id
      AND NOT success
      AND attempted_at > clock_timestamp() - INTERVAL '15 minutes';

    IF v_failures >= 10 THEN
        RETURN v_reject;
    END IF;

    IF COALESCE((event->>'valid')::boolean, false) THEN
        DELETE FROM public.login_attempts WHERE user_id = v_user_id AND NOT success;
    ELSE
        INSERT INTO public.login_attempts (user_id, success, attempted_at)
        VALUES (v_user_id, false, clock_timestamp());
        IF v_failures + 1 >= 10 THEN
            RETURN v_reject;
        END IF;
    END IF;
    RETURN jsonb_build_object('decision', 'continue');
END
$$;

CREATE OR REPLACE FUNCTION public.cleanup_login_attempts(p_retention_days INT DEFAULT 30)
RETURNS INT
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_deleted INT;
BEGIN
    DELETE FROM public.login_attempts
    WHERE attempted_at < now() - make_interval(days => GREATEST(p_retention_days, 1));
    GET DIAGNOSTICS v_deleted = ROW_COUNT;
    RETURN v_deleted;
END
$$;

-- ============================================================
-- Execute privileges
-- ============================================================

REVOKE ALL ON FUNCTION
    public.health_check_ping(),
    public.apply_revenuecat_event(TEXT, TEXT, UUID[], TEXT, BIGINT),
    public.apply_revenuecat_transfer(TEXT, UUID[], UUID[], BIGINT),
    public.weekly_digest_batch(TIMESTAMPTZ, UUID, INT, BOOLEAN),
    public.claim_share_notification(UUID, UUID),
    public.expired_deleted_loci(INT, INT),
    public.purge_deleted_loci(UUID[], INT),
    public.hook_password_attempt(JSONB),
    public.cleanup_login_attempts(INT)
    FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION
    public.health_check_ping(),
    public.apply_revenuecat_event(TEXT, TEXT, UUID[], TEXT, BIGINT),
    public.apply_revenuecat_transfer(TEXT, UUID[], UUID[], BIGINT),
    public.weekly_digest_batch(TIMESTAMPTZ, UUID, INT, BOOLEAN),
    public.claim_share_notification(UUID, UUID),
    public.expired_deleted_loci(INT, INT),
    public.purge_deleted_loci(UUID[], INT),
    public.hook_password_attempt(JSONB),
    public.cleanup_login_attempts(INT)
    TO service_role;

DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'supabase_auth_admin') THEN
        GRANT USAGE ON SCHEMA public TO supabase_auth_admin;
        GRANT EXECUTE ON FUNCTION public.hook_password_attempt(JSONB) TO supabase_auth_admin;
    END IF;
END
$$;

-- PostgREST caches the schema; tell a running one to look again.
NOTIFY pgrst, 'reload schema';
