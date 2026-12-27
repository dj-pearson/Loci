import { Hono } from 'hono';
import {
  findProfileId,
  getSupabaseAdmin,
  jwtMiddleware,
  type JwtEnv,
} from '../middleware/auth.js';
import { rateLimitDefault } from '../middleware/rate-limit.js';
import { apiError, internalError, invalidRequest, parseJsonObject } from '../lib/http.js';
import { log, type RequestLogEnv } from '../lib/logger.js';
import { captureError } from '../lib/crash-reporting.js';
import { revokeAppleGrant } from '../lib/apple-revoke.js';

const accountDelete = new Hono<JwtEnv & RequestLogEnv>();

// Not authMiddleware: that needs a profile row, and a retry may no longer have one.
accountDelete.use('/*', jwtMiddleware, rateLimitDefault);

const STORAGE_PAGE_SIZE = 100;
const REAUTH_WINDOW_MS = 10 * 60 * 1000;

/** Names the step that failed, for the log. The caller only sees a reference id. */
class DeletionFailure extends Error {
  constructor(
    readonly step: string,
    message: string
  ) {
    super(`${step}: ${message}`);
  }
}

async function removeAllAudio(userId: string): Promise<number> {
  const bucket = getSupabaseAdmin().storage.from('loci-audio');
  let removed = 0;

  // Always the first page: removing it moves the rest up.
  for (;;) {
    const { data: page, error } = await bucket.list(userId, { limit: STORAGE_PAGE_SIZE });
    if (error) throw new DeletionFailure('storage-list', error.message);
    if (!page.length) return removed;

    const paths = page.map((file) => `${userId}/${file.name}`);
    const { data: gone, error: removeError } = await bucket.remove(paths);
    if (removeError) throw new DeletionFailure('storage-remove', removeError.message);
    if (!gone.length) throw new DeletionFailure('storage-remove', 'nothing was removed');

    removed += gone.length;
  }
}

/**
 * POST /api/account/delete
 *
 * Deleting the auth user cascades to the profile, notes, households and
 * memberships in one transaction, so it goes last and there is no half-deleted
 * state to get stuck in: if anything fails, the same request can be sent again.
 */
accountDelete.post('/delete', async (c) => {
  const user = c.get('user');

  const signedInAtMs = user.signedInAtMs;
  if (signedInAtMs === null || Date.now() - signedInAtMs > REAUTH_WINDOW_MS) {
    return apiError(c, 403, 'reauth_required', 'Sign in again to delete your account.');
  }

  const text = await c.req.text();
  const body = text.trim() ? parseJsonObject(text) : {};
  if (!body) return invalidRequest(c);
  const appleCode = body.appleAuthorizationCode;
  if (appleCode !== undefined && (typeof appleCode !== 'string' || !appleCode)) {
    return invalidRequest(c, 'appleAuthorizationCode must be a string.');
  }

  try {
    const supabase = getSupabaseAdmin();

    // Best effort: an Apple outage must not keep someone's data here.
    if (appleCode) await revokeAppleGrant(appleCode);

    const userId = await findProfileId(user.id);
    const audioObjectsRemoved = userId ? await removeAllAudio(userId) : 0;

    // Rows from before attempts were keyed by user id do not cascade.
    if (user.email) {
      const { error } = await supabase
        .from('login_attempts')
        .delete()
        .eq('email', user.email.toLowerCase());
      if (error) throw new DeletionFailure('login-attempts', error.message);
    }

    const { error } = await supabase.auth.admin.deleteUser(user.id);
    if (error && error.status !== 404) {
      throw new DeletionFailure('auth-user', error.message);
    }

    // After the account, because GoTrue records the deletion with the address in it. The
    // account is gone by now, so a failure is not the caller's: the daily job finishes it.
    const { error: auditError } = await supabase.rpc('delete_auth_audit_entries', {
      p_auth_id: user.id,
      p_email: user.email ?? '',
    });
    if (auditError) {
      log.error('sign-in records not removed yet', { authId: user.id, error: auditError.message });
    }

    log.info('account deleted', { authId: user.id, audioObjectsRemoved });
    return c.json({ success: true });
  } catch (error) {
    const requestId = c.get('requestId');
    log.error('account deletion failed', {
      requestId,
      authId: user.id,
      error: error instanceof Error ? error.message : String(error),
    });
    captureError(error, { requestId, route: '/api/account/delete' });
    return internalError(
      c,
      requestId
        ? `Your account was not deleted. Try again, or contact support with reference ${requestId}.`
        : 'Your account was not deleted. Try again.'
    );
  }
});

export default accountDelete;
