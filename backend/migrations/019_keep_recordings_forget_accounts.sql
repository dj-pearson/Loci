-- Migration: 019_keep_recordings_forget_accounts
--
-- US-236: an edit from a device that has not seen the recording yet no longer removes it.
-- US-253: GoTrue records every sign-in with the email and IP address and never deletes
-- the record, also not when the account is deleted.

-- ============================================================
-- Recordings
-- ============================================================

-- As in 013, plus the audio_url line.
CREATE OR REPLACE FUNCTION public.normalize_locus()
RETURNS TRIGGER
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_now TIMESTAMPTZ := clock_timestamp();
BEGIN
    IF TG_OP = 'INSERT' THEN
        NEW.client_updated_at := LEAST(COALESCE(NEW.client_updated_at, v_now), v_now);
    ELSE
        NEW.client_updated_at :=
            LEAST(COALESCE(NEW.client_updated_at, OLD.client_updated_at), v_now);
        -- An edit made before the stored one arrives late when a device was offline.
        -- Keep the stored row; the caller gets it back and adopts it.
        IF NEW.client_updated_at < OLD.client_updated_at THEN
            RETURN OLD;
        END IF;
        NEW.created_at := OLD.created_at;
        -- A note is pushed before its recording, so a second device can hold the row
        -- without a path. No feature removes a recording and keeps the note.
        NEW.audio_url := COALESCE(NEW.audio_url, OLD.audio_url);
    END IF;

    NEW.updated_at := v_now;
    NEW.category := lower(trim(NEW.category));
    NEW.created_by_name := (SELECT u.display_name FROM public.users u WHERE u.id = NEW.user_id);

    IF NEW.deleted_at IS NOT NULL THEN
        IF TG_OP = 'UPDATE' AND OLD.deleted_at IS NOT NULL THEN
            NEW.deleted_at := OLD.deleted_at;
        ELSE
            NEW.deleted_at := v_now;
        END IF;
        -- The tombstone stays readable to co-members so they can drop their copy.
        -- What the note said should not.
        NEW.transcription := '';
        NEW.location_name := NULL;
        NEW.audio_url := NULL;
    END IF;

    RETURN NEW;
END
$$;

-- ============================================================
-- Sign-in records
-- ============================================================

-- Call after the account is gone: GoTrue records the deletion itself, with the address.
CREATE OR REPLACE FUNCTION public.delete_auth_audit_entries(p_auth_id UUID, p_email TEXT)
RETURNS INT
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_deleted INT;
BEGIN
    DELETE FROM auth.audit_log_entries
    WHERE payload->>'actor_id' = p_auth_id::text
       OR payload->'traits'->>'user_id' = p_auth_id::text
       OR (p_email <> '' AND lower(p_email) IN (
              lower(payload->>'actor_username'), lower(payload->'traits'->>'user_email')));
    GET DIAGNOSTICS v_deleted = ROW_COUNT;
    RETURN v_deleted;
END
$$;

-- Daily. Also catches accounts deleted another way, or while the call above failed. The
-- nil uuid is GoTrue's actor for requests made with the service key.
CREATE OR REPLACE FUNCTION public.cleanup_auth_audit_log(p_retention_days INT DEFAULT 30)
RETURNS INT
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_deleted INT;
BEGIN
    DELETE FROM auth.audit_log_entries e
    WHERE e.created_at IS NULL
       OR e.created_at < now() - make_interval(days => GREATEST(p_retention_days, 1))
       OR EXISTS (
           SELECT 1
           FROM (VALUES (e.payload->>'actor_id'), (e.payload->'traits'->>'user_id')) person (id)
           WHERE person.id <> '00000000-0000-0000-0000-000000000000'
             AND NOT EXISTS (SELECT 1 FROM auth.users u WHERE u.id::text = person.id)
       );
    GET DIAGNOSTICS v_deleted = ROW_COUNT;
    RETURN v_deleted;
END
$$;

REVOKE ALL ON FUNCTION
    public.delete_auth_audit_entries(UUID, TEXT),
    public.cleanup_auth_audit_log(INT)
    FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION
    public.delete_auth_audit_entries(UUID, TEXT),
    public.cleanup_auth_audit_log(INT)
    TO service_role;

NOTIFY pgrst, 'reload schema';
