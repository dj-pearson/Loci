import { Hono } from 'hono';
import { authMiddleware, getSupabaseAdmin, type AuthEnv } from '../middleware/auth.js';
import { rateLimitDefault } from '../middleware/rate-limit.js';
import { isValidUUID } from '../middleware/validate.js';
import { apiError, internalError, invalidRequest, readJsonObject } from '../lib/http.js';
import { log } from '../lib/logger.js';
import { pushAndPrune } from '../lib/push-tokens.js';

const notifyShare = new Hono<AuthEnv>();

interface Claim {
  status: 'claimed' | 'already_sent' | 'not_shared' | 'not_author' | 'not_found';
  author_name?: string;
  recipients?: Array<{ user_id: string; apns_token: string | null; fcm_token: string | null }>;
}

// POST /api/household/notify-share
notifyShare.post('/', authMiddleware, rateLimitDefault, async (c) => {
  const body = await readJsonObject(c);
  if (!body) return invalidRequest(c);
  const { locusId } = body;
  if (!isValidUUID(locusId)) return invalidRequest(c, 'locusId must be a UUID.');

  // The claim checks authorship and records the send in one statement, so two
  // devices reporting the same share cannot both notify.
  const { data, error } = await getSupabaseAdmin().rpc('claim_share_notification', {
    p_locus_id: locusId,
    p_user_id: c.get('userId'),
  });
  if (error) {
    log.error('share notification claim failed', { error: error.message });
    return internalError(c);
  }

  const claim = data as Claim;
  switch (claim.status) {
    case 'not_found':
      return apiError(c, 404, 'not_found', 'No such note.');
    case 'not_author':
      return apiError(c, 403, 'not_author', 'Only the author can announce a note.');
    case 'not_shared':
      return apiError(c, 409, 'not_shared', 'This note is not shared.');
    case 'already_sent':
      return c.json({ status: 'already_sent' });
  }

  // No transcription and no place: this shows on lock screens and passes through
  // Apple and Google.
  const message = {
    title: 'Lociate',
    body: `${claim.author_name || 'Someone'} shared a note with your household.`,
    locusId: locusId.toLowerCase(),
    collapseId: `share-${locusId.toLowerCase()}`,
    threadId: 'household-share',
  };
  await Promise.all(
    (claim.recipients ?? []).map((recipient) =>
      pushAndPrune(
        {
          userId: recipient.user_id,
          apnsToken: recipient.apns_token,
          fcmToken: recipient.fcm_token,
        },
        message
      )
    )
  );
  return c.json({ status: 'sent' });
});

export default notifyShare;
