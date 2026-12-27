import { createMiddleware } from 'hono/factory';
import type { Context } from 'hono';
import { apiError, secretsMatch } from '../lib/http.js';

/** True when the request carries `Authorization: Bearer <INTERNAL_JOB_TOKEN>`. */
export function hasInternalToken(c: Context): boolean {
  const expected = process.env.INTERNAL_JOB_TOKEN;
  if (!expected) return false;
  return secretsMatch(c.req.header('Authorization'), `Bearer ${expected}`);
}

/**
 * Guards operator-only routes. With no token configured the route answers 404, so
 * a deployment that forgot the variable is closed rather than open.
 */
export const internalAuth = createMiddleware(async (c, next) => {
  if (!process.env.INTERNAL_JOB_TOKEN) {
    return apiError(c, 404, 'not_found', 'No such route.');
  }
  if (!hasInternalToken(c)) {
    return apiError(c, 401, 'unauthorized', 'A valid job token is required.');
  }
  await next();
});
