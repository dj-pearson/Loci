import { Hono } from 'hono';
import { authMiddleware, getSupabaseAdmin, type AuthEnv } from '../middleware/auth.js';
import { rateLimitDefault } from '../middleware/rate-limit.js';
import { apiError, internalError } from '../lib/http.js';
import { log } from '../lib/logger.js';
import { lookUpTier, type Tier } from '../lib/revenuecat.js';

const subscriptionRefresh = new Hono<AuthEnv>();

/**
 * POST /api/subscription/refresh
 *
 * Stores the plan RevenueCat has for the caller. A plan bought before signing in
 * belongs to an anonymous customer, whose webhook event names nobody here, and
 * attaching it to the account at sign-in sends no event.
 */
subscriptionRefresh.post('/', authMiddleware, rateLimitDefault, async (c) => {
  const authId = c.get('user').id.toLowerCase();
  const askedAt = new Date().toISOString();

  let found: Tier;
  try {
    found = await lookUpTier(authId);
  } catch (error) {
    log.error('subscription lookup failed', {
      userId: c.get('userId'),
      error: error instanceof Error ? error.message : String(error),
    });
    return apiError(c, 503, 'store_unavailable', 'Your plan could not be checked. Try again later.');
  }

  const { data: tier, error } = await getSupabaseAdmin().rpc('sync_subscription_tier', {
    p_auth_id: authId,
    p_tier: found,
    p_checked_at: askedAt,
  });
  if (error || !tier) {
    log.error('storing the looked-up plan failed', { error: error?.message ?? 'no profile' });
    return internalError(c);
  }
  return c.json({ tier });
});

export default subscriptionRefresh;
