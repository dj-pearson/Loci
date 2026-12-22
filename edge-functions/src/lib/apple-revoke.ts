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

export async function revokeAppleGrant(
  authorizationCode: string,
  post: typeof fetch = fetch
): Promise<RevokeOutcome> {
  const clientId = process.env.APPLE_CLIENT_ID;
  const clientSecret = process.env.APPLE_SECRET;
  if (!clientId || !clientSecret) {
    log.warn('apple grant not revoked: APPLE_CLIENT_ID or APPLE_SECRET is not set');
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
