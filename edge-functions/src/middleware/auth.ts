import { createMiddleware } from 'hono/factory';
import { createClient, type SupabaseClient } from '@supabase/supabase-js';
import type { Context } from 'hono';
import { apiError, internalError, parseJsonObject } from '../lib/http.js';
import { log } from '../lib/logger.js';

export interface AuthUser {
  /** auth.users.id, the JWT `sub`. */
  id: string;
  email?: string;
  /** Latest proven sign-in in ms since the epoch, or null when nothing states one. */
  signedInAtMs: number | null;
}

export interface JwtEnv {
  Variables: { user: AuthUser };
}

export interface AuthEnv {
  Variables: {
    user: AuthUser;
    /** public.users.id */
    userId: string;
  };
}

let admin: { url: string; key: string; client: SupabaseClient } | null = null;

/** The service-role client. It bypasses RLS, so every query must filter by caller. */
export function getSupabaseAdmin(): SupabaseClient {
  const url = process.env.SUPABASE_URL;
  const key = process.env.SUPABASE_SERVICE_KEY;
  if (!url || !key) {
    throw new Error('Missing SUPABASE_URL or SUPABASE_SERVICE_KEY');
  }
  if (admin?.url !== url || admin.key !== key) {
    const client = createClient(url, key, {
      auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
    });
    admin = { url, key, client };
  }
  return admin.client;
}

/**
 * When the user last typed a password or used Apple. `iat` is deliberately not
 * read: a refresh issues a new one, so it says nothing about the person. The token
 * has already been verified by GoTrue when this runs.
 */
export function signedInAt(token: string, lastSignInAt: string | undefined): number | null {
  const times: number[] = [];

  const fromProfile = lastSignInAt ? Date.parse(lastSignInAt) : NaN;
  if (Number.isFinite(fromProfile)) times.push(fromProfile);

  const payload = token.split('.')[1] ?? '';
  const claims = parseJsonObject(Buffer.from(payload, 'base64url').toString('utf8'));
  if (Array.isArray(claims?.amr)) {
    for (const entry of claims.amr as unknown[]) {
      const at = (entry as { timestamp?: unknown } | null)?.timestamp;
      if (typeof at === 'number' && Number.isFinite(at)) times.push(at * 1000);
    }
  }

  return times.length ? Math.max(...times) : null;
}

/** Verifies the token with GoTrue. Returns the user, or the response to send. */
async function authenticate(c: Context): Promise<AuthUser | Response> {
  const token = /^Bearer (\S+)$/.exec(c.req.header('Authorization') ?? '')?.[1];
  if (!token) {
    return apiError(c, 401, 'unauthorized', 'Sign in to continue.');
  }

  const { data, error } = await getSupabaseAdmin().auth.getUser(token);
  if (error && !(error.status && error.status >= 400 && error.status < 500)) {
    // GoTrue is down or unreachable. A 401 here would sign people out over an outage.
    log.error('token check failed', { error: error.message, status: error.status });
    return internalError(c);
  }
  if (error || !data.user) {
    return apiError(c, 401, 'unauthorized', 'Your session has expired. Sign in again.');
  }

  return {
    id: data.user.id,
    email: data.user.email,
    signedInAtMs: signedInAt(token, data.user.last_sign_in_at),
  };
}

/** The internal id for a login, null when there is no profile row. Throws on a failed query. */
export async function findProfileId(authId: string): Promise<string | null> {
  const { data, error } = await getSupabaseAdmin()
    .from('users')
    .select('id')
    .eq('auth_id', authId)
    .maybeSingle();
  if (error) throw new Error(`profile lookup failed: ${error.message}`);
  return (data?.id as string | undefined) ?? null;
}

/** Valid JWT only. For account deletion, which must work when the profile is gone. */
export const jwtMiddleware = createMiddleware<JwtEnv>(async (c, next) => {
  const user = await authenticate(c);
  if (user instanceof Response) return user;
  c.set('user', user);
  await next();
});

/** Valid JWT and a profile. */
export const authMiddleware = createMiddleware<AuthEnv>(async (c, next) => {
  const user = await authenticate(c);
  if (user instanceof Response) return user;

  const profileId = await findProfileId(user.id);
  if (!profileId) {
    return apiError(c, 404, 'profile_not_found', 'No profile exists for this account.');
  }

  c.set('user', user);
  c.set('userId', profileId);
  await next();
});
