-- Migration: 013_loci_sync
--
-- US-236, US-237, US-238: gives clients coordinates they can read, tombstones,
-- a server-owned updated_at to use as a cursor, and a free-tier cap that neither
-- blocks edits nor misses bulk inserts. The wire format is in docs/API_CONTRACT.md.

-- The columns, the backfill of existing rows and the checks go in together, once.
-- client_updated_at is the marker: when it exists this block has run, and running
-- the backfill again would overwrite every client edit time and move every cursor.
DO $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 'loci'
          AND column_name = 'client_updated_at'
    ) THEN
        RETURN;
    END IF;

    ALTER TABLE public.loci
        ADD COLUMN IF NOT EXISTS latitude DOUBLE PRECISION
            GENERATED ALWAYS AS (ST_Y(location::geometry)) STORED,
        ADD COLUMN IF NOT EXISTS longitude DOUBLE PRECISION
            GENERATED ALWAYS AS (ST_X(location::geometry)) STORED,
        ADD COLUMN IF NOT EXISTS client_updated_at TIMESTAMPTZ,
        ADD COLUMN IF NOT EXISTS deleted_at TIMESTAMPTZ;

    -- ========================================================
    -- Existing rows
    -- ========================================================

    -- updated_at came from device clocks. One from a fast clock would sit ahead of
    -- every cursor, so cap it at now.
    UPDATE public.loci
    SET client_updated_at = LEAST(updated_at, now()),
        updated_at = LEAST(updated_at, now()),
        is_shared = is_shared AND household_id IS NOT NULL,
        category = CASE
            WHEN lower(trim(category)) IN ('general', 'food', 'shopping', 'parking', 'health',
                                           'travel', 'tip', 'warning', 'home', 'outdoor')
                THEN lower(trim(category))
            ELSE 'general'
        END;

    -- The server-side summary job is gone; retire the notes it wrote. A user could have
    -- typed the same author name, so match the other columns that job always set.
    UPDATE public.loci
    SET deleted_at = now(), updated_at = now(), transcription = '', location_name = NULL
    WHERE created_by_name = 'AI Summary'
      AND category = 'general'
      AND audio_url IS NULL
      AND NOT is_shared;

    ALTER TABLE public.loci
        ALTER COLUMN client_updated_at SET DEFAULT now(),
        ALTER COLUMN client_updated_at SET NOT NULL,
        ADD CONSTRAINT loci_category_check CHECK (
            category IN ('general', 'food', 'shopping', 'parking', 'health',
                         'travel', 'tip', 'warning', 'home', 'outdoor')
        ),
        ADD CONSTRAINT loci_shared_needs_household_check
            CHECK (NOT is_shared OR household_id IS NOT NULL);
END
$$;

COMMENT ON COLUMN public.loci.updated_at IS
    'Set by the server on every write. Sync cursor.';
COMMENT ON COLUMN public.loci.client_updated_at IS
    'When the user made the edit. Decides conflicts; never used as a cursor.';
COMMENT ON COLUMN public.loci.deleted_at IS
    'Tombstone. Rows are purged 30 days later by purge_deleted_loci().';

-- ============================================================
-- Every write
-- ============================================================

-- SECURITY DEFINER so an owner removing a member, or a co-member path, can still
-- resolve the author's name under RLS.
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
REVOKE ALL ON FUNCTION public.normalize_locus() FROM PUBLIC;

-- ============================================================
-- Free tier cap
-- ============================================================

-- VOLATILE, not STABLE as in 008: a STABLE function keeps the statement's snapshot
-- and cannot see rows the same statement already inserted.
CREATE OR REPLACE FUNCTION public.check_loci_tier_limit()
RETURNS TRIGGER
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_tier TEXT;
    v_active INT;
    v_max CONSTANT INT := 10;
BEGIN
    IF NEW.is_archived OR NEW.deleted_at IS NOT NULL THEN
        RETURN NEW;
    END IF;

    IF TG_OP = 'UPDATE' THEN
        IF NOT OLD.is_archived AND OLD.deleted_at IS NULL AND NEW.user_id = OLD.user_id THEN
            RETURN NEW;
        END IF;
    ELSIF EXISTS (SELECT 1 FROM public.loci WHERE id = NEW.id) THEN
        -- BEFORE INSERT also fires for ON CONFLICT DO UPDATE. The UPDATE trigger
        -- then decides whether this write makes the row active.
        RETURN NEW;
    END IF;

    SELECT subscription_tier INTO v_tier FROM public.users WHERE id = NEW.user_id;
    IF v_tier IN ('premium', 'family') THEN
        RETURN NEW;
    END IF;

    -- Serialize this user's additions so two requests cannot both count 9.
    PERFORM pg_advisory_xact_lock(hashtextextended('loci_cap:' || NEW.user_id::text, 0));

    SELECT count(*) INTO v_active
    FROM public.loci
    WHERE user_id = NEW.user_id
      AND NOT is_archived
      AND deleted_at IS NULL;

    IF v_active >= v_max THEN
        RAISE EXCEPTION 'Free tier limit reached: maximum % active loci', v_max
            USING ERRCODE = 'P0001', HINT = 'tier_limit';
    END IF;

    RETURN NEW;
END
$$;
REVOKE ALL ON FUNCTION public.check_loci_tier_limit() FROM PUBLIC, anon, authenticated;

-- Triggers fire in name order. The cap must see the row after normalize_locus has
-- settled deleted_at and discarded stale edits.
DROP TRIGGER IF EXISTS enforce_loci_tier_limit ON public.loci;
DROP TRIGGER IF EXISTS loci_10_normalize ON public.loci;
DROP TRIGGER IF EXISTS loci_20_tier_limit ON public.loci;
CREATE TRIGGER loci_10_normalize
    BEFORE INSERT OR UPDATE ON public.loci
    FOR EACH ROW EXECUTE FUNCTION public.normalize_locus();
CREATE TRIGGER loci_20_tier_limit
    BEFORE INSERT OR UPDATE ON public.loci
    FOR EACH ROW EXECUTE FUNCTION public.check_loci_tier_limit();

-- ============================================================
-- Indexes for the two pull queries and the purge
-- ============================================================

CREATE INDEX IF NOT EXISTS idx_loci_user_updated
    ON public.loci (user_id, updated_at, id);
CREATE INDEX IF NOT EXISTS idx_loci_household_updated
    ON public.loci (household_id, updated_at, id) WHERE is_shared;
CREATE INDEX IF NOT EXISTS idx_loci_deleted
    ON public.loci (deleted_at) WHERE deleted_at IS NOT NULL;
