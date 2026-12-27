-- Migration: 024_push_token_owner
--
-- 018 moved a token to whoever registered it last. Anyone who learned another phone's
-- token could take it: their pushes went to that phone, and its owner's stopped. A token
-- now changes hands only once its current account has let go of it, on sign-out
-- (unregister_push_token), when the platform reports it dead, or when that account is
-- deleted. The apps give up their token on sign-out (iOS unregisters from APNs, Android
-- deletes its FCM token), so the next account on a phone registers a fresh one anyway.
--
-- Registering a token that someone else holds changes nothing and is not an error: an
-- error would tell the caller that the token exists.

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
    SET platform = EXCLUDED.platform, registered_at = EXCLUDED.registered_at
    WHERE d.user_id = EXCLUDED.user_id;
    -- Tokens change on a reinstall. Dead ones go at the next send; this bounds the rest.
    DELETE FROM public.push_devices
    WHERE user_id = v_user_id AND token NOT IN (
        SELECT token FROM public.push_devices WHERE user_id = v_user_id
        ORDER BY registered_at DESC LIMIT 10);
END
$$;

-- As in 018, with the same rule for clients that still write the columns.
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
        INSERT INTO public.push_devices AS d (token, user_id, platform, registered_at)
        VALUES (v_token, NEW.id, v_platform, clock_timestamp())
        ON CONFLICT (token) DO UPDATE
        SET platform = EXCLUDED.platform, registered_at = EXCLUDED.registered_at
        WHERE d.user_id = EXCLUDED.user_id;
    END IF;
    RETURN NULL;
END
$$;
