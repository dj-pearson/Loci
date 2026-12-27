import { Hono } from 'hono';
import { getSupabaseAdmin } from '../middleware/auth.js';
import { internalAuth } from '../middleware/internal-auth.js';
import { invalidRequest, parseJsonObject } from '../lib/http.js';
import type { DispatchOptions, PushDevice } from '../lib/push.js';
import { pushAndPrune } from '../lib/push-tokens.js';

const pushDigest = new Hono();

const PAGE_SIZE = 500;
const CONCURRENT_SENDS = 10;

export interface DigestResult {
  sent: number;
  skipped: number;
  /** Tokens the platform rejected as permanently dead, now forgotten. */
  invalidated: number;
}

interface DigestRow {
  user_id: string;
  devices: PushDevice[];
  weekly_count: number;
  total_count: number;
  top_location: string | null;
}

export interface DigestOptions {
  push?: DispatchOptions;
  /** Sends to everyone eligible now, whatever their local time. */
  ignoreSchedule?: boolean;
}

function digestBody(row: DigestRow): string {
  const notes = (count: number) => `${count || 'no'} ${count === 1 ? 'note' : 'notes'}`;
  const total = Number(row.total_count);
  // The place covers all notes, not this week's, and with one note it would say nothing.
  const place = total > 1 && row.top_location ? `, most at ${row.top_location}` : '';
  return `You saved ${notes(Number(row.weekly_count))} this week. You have ${notes(total)} in all${place}.`;
}

/**
 * Runs hourly. The database picks the people whose local time is Sunday 10:00, who
 * have the digest on and who were active this month. A failed query throws, so the
 * run is recorded as failed instead of as "nobody to send to".
 */
export async function generateDigests(options: DigestOptions = {}): Promise<DigestResult> {
  const result: DigestResult = { sent: 0, skipped: 0, invalidated: 0 };
  // One clock for the whole run, or a page fetched at 11:00 would come back empty.
  const now = new Date().toISOString();
  let after: string | null = null;

  for (;;) {
    const { data, error } = await getSupabaseAdmin().rpc('weekly_digest_batch', {
      p_now: now,
      p_after: after,
      p_limit: PAGE_SIZE,
      p_ignore_schedule: options.ignoreSchedule ?? false,
    });
    if (error) throw new Error(`digest query failed: ${error.message}`);
    const rows = (data ?? []) as DigestRow[];

    for (let i = 0; i < rows.length; i += CONCURRENT_SENDS) {
      await Promise.all(
        rows.slice(i, i + CONCURRENT_SENDS).map(async (row) => {
          const outcome = await pushAndPrune(
            { userId: row.user_id, devices: row.devices },
            {
              title: 'Your week in Lociate',
              body: digestBody(row),
              threadId: 'weekly-digest',
              // A repeated run replaces the notification instead of stacking one.
              collapseId: 'weekly-digest',
            },
            options.push
          );
          result.invalidated += outcome.invalid.length;
          if (outcome.delivered.length > 0) result.sent++;
          else if (outcome.invalid.length === 0) result.skipped++;
        })
      );
    }

    if (rows.length < PAGE_SIZE) return result;
    after = rows[rows.length - 1].user_id;
  }
}

// POST /api/digest/run, for operators.
pushDigest.post('/run', internalAuth, async (c) => {
  const text = await c.req.text();
  const body = text.trim() ? parseJsonObject(text) : {};
  if (!body) return invalidRequest(c);
  return c.json(await generateDigests({ ignoreSchedule: body.ignoreSchedule === true }));
});

export default pushDigest;
