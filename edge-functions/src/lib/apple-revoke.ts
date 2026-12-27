import { log } from './logger.js';

/**
 * Revokes a Sign in with Apple grant when an account is deleted, as App Store
 * guideline 5.1.1(v) asks. The authorization code comes from the sign-in the app
 * performs right before deleting, so no Apple token is ever stored.
 *
 * APPLE_SECRET is the client-secret JWT GoTrue already uses. It is issued for
 * APPLE_CLIENT_ID, which is the bundle id a native authorization code belongs to.
 */

const TOKEN_URL = 'https://appleid.apple.com/auth/token';
const REVOKE_URL = 'https://appleid.apple.com/auth/revoke';
const TIMEOUT_MS = 10_000;

export type RevokeOutcome = 'revoked' | 'not_configured' | 'failed';

/** Apple accepts a client secret for at most six months; this warns a month ahead. */
const EXPIRY_WARNING_MS = 30 * 24 * 60 * 60 * 1000;

export interface AppleSecretStatus {
  status: 'healthy' | 'unhealthy' | 'skipped';
  error?: string;
  expiresAt?: string;
}

/**
 * Whether account deletion can revoke Apple grants. An empty or expired APPLE_SECRET
 * still lets people sign in (GoTrue checks less), so nothing else would show it.
 * Missing is only acceptable outside production.
 */
export function appleSecretStatus(now = Date.now()): AppleSecretStatus {
  const secret = process.env.APPLE_SECRET;
  if (!process.env.APPLE_CLIENT_ID || !secret) {
    return process.env.NODE_ENV === 'production'
      ? { status: 'unhealthy', error: 'APPLE_CLIENT_ID or APPLE_SECRET is not set' }
      : { status: 'skipped', error: 'APPLE_CLIENT_ID or APPLE_SECRET is not set' };
  }
  let exp: unknown;
  try {
    exp = (JSON.parse(Buffer.from(secret.split('.')[1] ?? '', 'base64url').toString()) as {
      exp?: unknown;
    }).exp;
  } catch {
    exp = undefined;
  }
  if (typeof exp !== 'number') {
    return { status: 'unhealthy', error: 'APPLE_SECRET is not a JWT with an expiry' };
  }
  const expiresAt = new Date(exp * 1000).toISOString();
  if (exp * 1000 <= now) {
    return { status: 'unhealthy', error: `APPLE_SECRET expired at ${expiresAt}`, expiresAt };
  }
  if (exp * 1000 - now < EXPIRY_WARNING_MS) {
    return { status: 'healthy', error: `APPLE_SECRET expires at ${expiresAt}; rotate it`, expiresAt };
  }
  return { status: 'healthy', expiresAt };
}

export async function revokeAppleGrant(
  authorizationCode: string,
  post: typeof fetch = fetch
): Promise<RevokeOutcome> {
  const clientId = process.env.APPLE_CLIENT_ID;
  const clientSecret = process.env.APPLE_SECRET;
  if (!clientId || !clientSecret) {
    log.error('apple grant not revoked: APPLE_CLIENT_ID or APPLE_SECRET is not set');
    return 'not_configured';
  }

  const send = (url: string, fields: Record<string, string>) =>
    post(url, {
      method: 'POST',
      headers: { 'content-type': 'application/x-www-form-urlencoded' },
      body: new URLSearchParams({
        client_id: clientId,
        client_secret: clientSecret,
        ...fields,
      }).toString(),
      signal: AbortSignal.timeout(TIMEOUT_MS),
    });

  try {
    const exchange = await send(TOKEN_URL, {
      grant_type: 'authorization_code',
      code: authorizationCode,
    });
    if (!exchange.ok) throw new Error(`code exchange returned ${exchange.status}`);
    const tokens = (await exchange.json()) as { refresh_token?: string };
    if (!tokens.refresh_token) throw new Error('code exchange returned no refresh token');

    const revoke = await send(REVOKE_URL, {
      token: tokens.refresh_token,
      token_type_hint: 'refresh_token',
    });
    if (!revoke.ok) throw new Error(`revoke returned ${revoke.status}`);
    return 'revoked';
  } catch (error) {
    log.error('apple grant not revoked', {
      error: error instanceof Error ? error.message : String(error),
    });
    return 'failed';
  }
}
