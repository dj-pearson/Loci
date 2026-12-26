-- US-245: the weekly summary goes only to people whose notes sync: a paid plan, or a member
-- of a household. The apps show the switch to the same people, so nobody gets a summary
-- that they can't turn off. Only the plan condition is new; grants stay as they are.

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
          AND (u.subscription_tier <> 'free'
               OR EXISTS (SELECT 1 FROM public.household_members m WHERE m.user_id = u.id))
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

NOTIFY pgrst, 'reload schema';
