import { createHmac } from 'node:crypto';
import { Hono } from 'hono';
import { getSupabaseAdmin } from '../middleware/auth.js';
import { isValidUUID } from '../middleware/validate.js';
import {
  apiError,
  internalError,
  invalidRequest,
  parseJsonObject,
  secretsMatch,
} from '../lib/http.js';
import { log } from '../lib/logger.js';
import { higherTier, lookUpTier, tierFor, type Tier } from '../lib/revenuecat.js';

const syncSubscription = new Hono();

/**
 * RevenueCat signs each delivery attempt afresh, so this covers clock skew and
 * latency only. It is never compared with the event's own timestamp.
 */
const SIGNATURE_TOLERANCE_SECONDS = 5 * 60;

/** The customer has the listed entitlements from now on. */
const GRANTS = new Set([
  'INITIAL_PURCHASE',
  'RENEWAL',
  'NON_RENEWING_PURCHASE',
  'UNCANCELLATION',
  'SUBSCRIPTION_EXTENDED',
  'TEMPORARY_ENTITLEMENT_GRANT',
  'REFUND_REVERSED',
]);

/**
 * The entitlements end at `expiration_at_ms`. PRODUCT_CHANGE is in neither list on
 * purpose: it can announce a change that starts at the next renewal, and the
 * RENEWAL or INITIAL_PURCHASE that accompanies the real change states the tier.
 */
const ENDINGS = new Set(['CANCELLATION', 'EXPIRATION']);

/** X-RevenueCat-Webhook-Signature: `t=<unix seconds>,v1=<hex HMAC of "t.body">`. */
function signatureIsValid(header: string | undefined, body: string, secret: string): boolean {
  const fields = new Map(
    (header ?? '').split(',').map((part) => {
      const [key, ...rest] = part.trim().split('=');
      return [key, rest.join('=')] as const;
    })
  );
  const timestamp = fields.get('t') ?? '';
  const age = Math.abs(Date.now() / 1000 - Number(timestamp));
  if (!timestamp || !(age <= SIGNATURE_TOLERANCE_SECONDS)) return false;
  const expected = createHmac('sha256', secret).update(`${timestamp}.${body}`).digest('hex');
  return secretsMatch(fields.get('v1'), expected);
}

/** Lowercase auth uids in order. RevenueCat's own `$RCAnonymousID:` values drop out. */
function authIds(...candidates: unknown[]): string[] {
  return [...new Set(candidates.flat().filter(isValidUUID).map((id) => id.toLowerCase()))];
}

/** The plan stored for the first of these logins that has a profile. */
async function storedTier(ids: string[]): Promise<Tier | undefined> {
  const { data, error } = await getSupabaseAdmin()
    .from('users')
    .select('auth_id, subscription_tier')
    .in('auth_id', ids);
  if (error) throw new Error(error.message);
  const users = (data ?? []) as Array<{ auth_id: string; subscription_tier: Tier }>;
  return ids
    .map((id) => users.find((user) => user.auth_id === id))
    .find((user) => user !== undefined)?.subscription_tier;
}

// POST /api/webhook/revenuecat
syncSubscription.post('/', async (c) => {
  const secret = process.env.REVENUECAT_WEBHOOK_SECRET;
  if (!secret) log.error('REVENUECAT_WEBHOOK_SECRET is not set, webhook rejected');
  if (!secret || !secretsMatch(c.req.header('Authorization'), secret)) {
    return apiError(c, 401, 'unauthorized', 'The Authorization header is not the shared secret.');
  }

  const rawBody = await c.req.text();
  const signingSecret = process.env.REVENUECAT_WEBHOOK_SIGNING_SECRET;
  if (
    signingSecret &&
    !signatureIsValid(c.req.header('X-RevenueCat-Webhook-Signature'), rawBody, signingSecret)
  ) {
    return apiError(c, 401, 'unauthorized', 'The webhook signature is not valid.');
  }

  const event = parseJsonObject(rawBody)?.event as Record<string, unknown> | null | undefined;
  if (!event || typeof event !== 'object') return invalidRequest(c, 'event is required.');

  const { id, type, event_timestamp_ms: timestampMs } = event;
  if (
    typeof id !== 'string' ||
    !id ||
    typeof type !== 'string' ||
    !Number.isSafeInteger(timestampMs)
  ) {
    return invalidRequest(c, 'event needs id, type and event_timestamp_ms.');
  }

  const respond = (status: string, fields: Record<string, unknown> = {}) => {
    const level = status === 'unmatched' ? 'warn' : 'info';
    log[level]('revenuecat event', { eventId: id, type, status, ...fields });
    return c.json({ status });
  };

  try {
    const supabase = getSupabaseAdmin();

    // Checked before app_user_id, which a transfer does not have.
    if (type === 'TRANSFER') {
      const from = authIds(event.transferred_from);
      const to = authIds(event.transferred_to);
      if (!from.length && !to.length) return respond('unmatched');
      // Purchases can move from an anonymous customer, and either side can hold others,
      // so what each has now is asked. First, so a failure leaves the event unrecorded.
      const askedAt = new Date().toISOString();
      const tiers = await Promise.all(
        [...from, ...to].map(async (authId) => ({ authId, tier: await lookUpTier(authId) }))
      );
      const { data, error } = await supabase.rpc('apply_revenuecat_transfer', {
        p_event_id: id,
        p_from: from,
        p_to: to,
        p_event_timestamp_ms: timestampMs,
      });
      if (error) throw new Error(error.message);
      for (const { authId, tier } of tiers) {
        const { error: syncError } = await supabase.rpc('sync_subscription_tier', {
          p_auth_id: authId,
          p_tier: tier,
          p_checked_at: askedAt,
        });
        if (syncError) throw new Error(syncError.message);
      }
      return respond((data as { status: string }).status);
    }

    if (!GRANTS.has(type) && !ENDINGS.has(type)) return respond('ignored');

    const ids = authIds(event.app_user_id, event.original_app_user_id, event.aliases);
    if (!ids.length) return respond('unmatched');

    const customer = typeof event.app_user_id === 'string' ? event.app_user_id : ids[0];
    const named = tierFor(event.entitlement_ids);
    let tier: Tier;
    if (ENDINGS.has(type)) {
      const expiresAt = event.expiration_at_ms;
      const stillPaid = typeof expiresAt === 'number' && expiresAt > Date.now();
      if (stillPaid && type === 'CANCELLATION') {
        // Only auto-renew was turned off. EXPIRATION follows when the period ends.
        return respond('ignored', { reason: 'paid until expiration' });
      }
      // One purchase ended. A lifetime plan, or one from the other store, may remain.
      tier = await lookUpTier(customer);
    } else if (named) {
      // A Premium renewal says nothing about a Family purchase next to it.
      tier =
        named === 'premium' && (await storedTier(ids)) === 'family'
          ? higherTier(named, await lookUpTier(customer))
          : named;
    } else {
      // Granting nothing must not take away what the customer already has.
      log.error('revenuecat grant names no known entitlement', { eventId: id, type });
      return respond('ignored', { reason: 'no known entitlement' });
    }

    const { data, error } = await supabase.rpc('apply_revenuecat_event', {
      p_event_id: id,
      p_type: type,
      p_app_user_ids: ids,
      p_tier: tier,
      p_event_timestamp_ms: timestampMs,
    });
    if (error) throw new Error(error.message);
    return respond((data as { status: string }).status, { tier });
  } catch (error) {
    // A 5xx makes RevenueCat deliver the event again.
    log.error('revenuecat event failed', {
      eventId: id,
      type,
      error: error instanceof Error ? error.message : String(error),
    });
    return internalError(c);
  }
});

export default syncSubscription;
