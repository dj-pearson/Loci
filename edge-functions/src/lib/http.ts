import { createHash, timingSafeEqual } from 'node:crypto';
import type { Context } from 'hono';
import type { ContentfulStatusCode } from 'hono/utils/http-status';

/**
 * The error shape every route returns (docs/API_CONTRACT.md section 6). Clients
 * branch on `error`, so a code is part of the API; `message` is for people.
 */
export function apiError(
  c: Context,
  status: ContentfulStatusCode,
  error: string,
  message: string,
  extra: Record<string, unknown> = {}
) {
  return c.json({ error, message, ...extra }, status);
}

export function invalidRequest(c: Context, message = 'The request body must be a JSON object.') {
  return apiError(c, 400, 'invalid_request', message);
}

export function internalError(c: Context, message = 'Something went wrong. Try again later.') {
  return apiError(c, 500, 'internal_error', message);
}

/** The body as a JSON object, or null when it is anything else. */
export async function readJsonObject(c: Context): Promise<Record<string, unknown> | null> {
  return parseJsonObject(await c.req.text());
}

export function parseJsonObject(text: string): Record<string, unknown> | null {
  try {
    const parsed: unknown = JSON.parse(text);
    return parsed !== null && typeof parsed === 'object' && !Array.isArray(parsed)
      ? (parsed as Record<string, unknown>)
      : null;
  } catch {
    return null;
  }
}

/** Constant-time comparison. Hashing first makes the lengths equal. */
export function secretsMatch(given: string | undefined, expected: string): boolean {
  if (given === undefined) return false;
  const digest = (value: string) => createHash('sha256').update(value).digest();
  return timingSafeEqual(digest(given), digest(expected));
}
