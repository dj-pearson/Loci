-- Migration: 015_display_names
--
-- US-239: the sign-up trigger read only full_name while both apps send
-- display_name, and fell back to the account's email address, which household
-- members then saw. Names now never come from the email and stay in step across
-- users, household_members and loci.

CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    INSERT INTO public.users (auth_id, display_name)
    VALUES (NEW.id, COALESCE(
        NULLIF(trim(NEW.raw_user_meta_data->>'display_name'), ''),
        NULLIF(trim(NEW.raw_user_meta_data->>'full_name'), ''),
        NULLIF(trim(NEW.raw_user_meta_data->>'name'), ''),
        'User'
    ));
    RETURN NEW;
END
$$;

CREATE OR REPLACE FUNCTION public.normalize_display_name()
RETURNS TRIGGER
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    NEW.display_name := NULLIF(trim(left(trim(NEW.display_name), 50)), '');
    -- Apple sends an empty name on every sign-in after the first.
    IF NEW.display_name IS NULL AND TG_OP = 'UPDATE' THEN
        NEW.display_name := OLD.display_name;
    END IF;
    IF NEW.display_name IS NULL OR EXISTS (
        SELECT 1 FROM auth.users a
        WHERE a.id = NEW.auth_id AND lower(left(a.email, 50)) = lower(NEW.display_name)
    ) THEN
        NEW.display_name := 'User';
    END IF;
    RETURN NEW;
END
$$;
REVOKE ALL ON FUNCTION public.normalize_display_name() FROM PUBLIC;

DROP TRIGGER IF EXISTS users_20_display_name ON public.users;
CREATE TRIGGER users_20_display_name
    BEFORE INSERT OR UPDATE OF display_name ON public.users
    FOR EACH ROW EXECUTE FUNCTION public.normalize_display_name();

CREATE OR REPLACE FUNCTION public.sync_display_name()
RETURNS TRIGGER
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    UPDATE public.household_members
    SET display_name = NEW.display_name
    WHERE user_id = NEW.id AND display_name IS DISTINCT FROM NEW.display_name;
    -- normalize_locus() fills in the name and moves updated_at, so co-members
    -- receive the change on their next pull.
    UPDATE public.loci
    SET created_by_name = NEW.display_name
    WHERE user_id = NEW.id AND created_by_name IS DISTINCT FROM NEW.display_name;
    RETURN NULL;
END
$$;
REVOKE ALL ON FUNCTION public.sync_display_name() FROM PUBLIC;

DROP TRIGGER IF EXISTS users_sync_display_name ON public.users;
CREATE TRIGGER users_sync_display_name
    AFTER UPDATE OF display_name ON public.users
    FOR EACH ROW
    WHEN (OLD.display_name IS DISTINCT FROM NEW.display_name)
    EXECUTE FUNCTION public.sync_display_name();

-- ============================================================
-- Existing rows
-- ============================================================

-- Runs once, with the check that marks it done. After that the triggers above keep
-- the names right, and a re-run leaves the rows alone.
DO $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conrelid = 'public.users'::regclass AND conname = 'users_display_name_check'
    ) THEN
        RETURN;
    END IF;

    UPDATE public.users u
    SET display_name = COALESCE(
        NULLIF(trim(a.raw_user_meta_data->>'display_name'), ''),
        NULLIF(trim(a.raw_user_meta_data->>'full_name'), ''),
        NULLIF(trim(a.raw_user_meta_data->>'name'), ''),
        'User'
    )
    FROM auth.users a
    WHERE a.id = u.auth_id
      AND (u.display_name IS NULL
           OR trim(u.display_name) = ''
           OR char_length(u.display_name) > 50
           OR lower(u.display_name) = lower(a.email));

    -- Rows the update above did not touch can still hold an old copy.
    UPDATE public.household_members hm
    SET display_name = u.display_name
    FROM public.users u
    WHERE u.id = hm.user_id AND hm.display_name IS DISTINCT FROM u.display_name;

    UPDATE public.loci l
    SET created_by_name = u.display_name
    FROM public.users u
    WHERE u.id = l.user_id AND l.created_by_name IS DISTINCT FROM u.display_name;

    ALTER TABLE public.users
        ALTER COLUMN display_name SET DEFAULT 'User',
        ALTER COLUMN display_name SET NOT NULL,
        ADD CONSTRAINT users_display_name_check CHECK (char_length(display_name) BETWEEN 1 AND 50);
END
$$;
