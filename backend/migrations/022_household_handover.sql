-- Migration: 022_household_handover
--
-- households.owner_id cascades from users (003), so an owner deleting their account
-- deleted the household, and with it every member's sharing. The household now passes
-- to the member who joined first, and goes only when nobody else is left.
--
-- A trigger rather than a step in the edge route: it runs inside the same delete, so
-- there is no state in which the owner is gone and the household has nobody in charge,
-- and an account removed some other way (the dashboard, GoTrue's admin API) is covered.

CREATE OR REPLACE FUNCTION public.hand_over_households()
RETURNS TRIGGER
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_household UUID;
    v_heir UUID;
BEGIN
    FOR v_household IN
        SELECT id FROM public.households WHERE owner_id = OLD.id ORDER BY id FOR UPDATE
    LOOP
        SELECT hm.user_id INTO v_heir
        FROM public.household_members hm
        WHERE hm.household_id = v_household AND hm.user_id <> OLD.id
        ORDER BY hm.joined_at, hm.id
        LIMIT 1;

        IF v_heir IS NULL THEN
            DELETE FROM public.households WHERE id = v_household;
        ELSE
            UPDATE public.households SET owner_id = v_heir WHERE id = v_household;
            UPDATE public.household_members
            SET role = CASE WHEN user_id = v_heir THEN 'owner' ELSE 'member' END
            WHERE household_id = v_household AND user_id IN (v_heir, OLD.id);
        END IF;
    END LOOP;
    RETURN OLD;
END
$$;
REVOKE ALL ON FUNCTION public.hand_over_households() FROM PUBLIC, anon, authenticated;

-- Before the row goes, so the foreign keys find no household left to cascade to.
DROP TRIGGER IF EXISTS users_05_hand_over_households ON public.users;
CREATE TRIGGER users_05_hand_over_households
    BEFORE DELETE ON public.users
    FOR EACH ROW EXECUTE FUNCTION public.hand_over_households();
