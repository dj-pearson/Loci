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
const MAX_FOLDER_DEPTH = 16;
const MAX_REMOVE_PASSES = 5;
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

type AudioBucket = ReturnType<ReturnType<typeof getSupabaseAdmin>['storage']['from']>;

/**
 * Every object path under `prefix`. Storage lists a folder as an entry whose id is null;
 * uploads made before 023 could create them.
 */
async function listTree(bucket: AudioBucket, prefix: string): Promise<string[]> {
  const paths: string[] = [];
  const folders: Array<[string, number]> = [[prefix, 0]];
  for (let next = folders.pop(); next; next = folders.pop()) {
    const [folder, depth] = next;
    if (depth > MAX_FOLDER_DEPTH) {
      throw new DeletionFailure('storage-list', `folders nested deeper than ${MAX_FOLDER_DEPTH}`);
    }
    // Nothing is removed while listing, so offsets stay put.
    for (let offset = 0; ; offset += STORAGE_PAGE_SIZE) {
      const { data: page, error } = await bucket.list(folder, { limit: STORAGE_PAGE_SIZE, offset });
      if (error) throw new DeletionFailure('storage-list', error.message);
      for (const entry of page) {
        const path = `${folder}/${entry.name}`;
        if (entry.id === null) folders.push([path, depth + 1]);
        else paths.push(path);
      }
      if (page.length < STORAGE_PAGE_SIZE) break;
    }
  }
  return paths;
}

/** Everything under the user's folder, at any depth. An empty folder is done. */
async function removeAllAudio(userId: string): Promise<number> {
  const bucket = getSupabaseAdmin().storage.from('loci-audio');
  let removed = 0;

  // Again after each pass, in case a phone was still uploading.
  for (let pass = 1; ; pass++) {
    const paths = await listTree(bucket, userId);
    if (!paths.length) return removed;
    if (pass > MAX_REMOVE_PASSES) {
      throw new DeletionFailure('storage-remove', `objects still there after ${MAX_REMOVE_PASSES} passes`);
    }

    let removedNow = 0;
    for (let i = 0; i < paths.length; i += STORAGE_PAGE_SIZE) {
      const { data: gone, error } = await bucket.remove(paths.slice(i, i + STORAGE_PAGE_SIZE));
      if (error) throw new DeletionFailure('storage-remove', error.message);
      removedNow += gone.length;
    }
    if (!removedNow) throw new DeletionFailure('storage-remove', 'nothing was removed');
    removed += removedNow;
  }
}

/**
 * POST /api/account/delete
 *
 * Deleting the auth user cascades to the profile, notes and memberships in one
 * transaction, so it goes last and there is no half-deleted state to get stuck in: if
 * anything fails, the same request can be sent again. In that same transaction a
 * household the user owns passes to its longest-standing other member, and is deleted
 * only when nobody else is in it (trigger users_05_hand_over_households, 022).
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
