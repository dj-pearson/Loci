import { Hono } from 'hono';
import {
  rateLimitHealth,
  rateLimitIp,
  rateLimitWebhook,
} from './middleware/rate-limit.js';
import householdInvite from './routes/household-invite.js';
import notifyShare from './routes/notify-share.js';
import subscriptionRefresh from './routes/subscription-refresh.js';
import syncSubscription from './routes/sync-subscription.js';
import pushDigest from './routes/push-digest.js';
import health from './routes/health.js';
import accountDelete from './routes/account-delete.js';
import { apiError, internalError } from './lib/http.js';
import { errorFields, log, requestLogger, type RequestLogEnv } from './lib/logger.js';
import { captureError } from './lib/crash-reporting.js';

/** Builds the app without listening, so tests can drive it. index.ts runs it. */
export function createApp() {
  const app = new Hono<RequestLogEnv>();

  // First, so every later line carries the same correlation id.
  app.use('*', requestLogger);

  app.onError((error, c) => {
    const fields = {
      requestId: c.get('requestId'),
      route: new URL(c.req.url).pathname,
      method: c.req.method,
    };
    log.error('unhandled route error', { ...fields, ...errorFields(error) });
    captureError(error, fields);
    return internalError(c);
  });
  app.notFound((c) => apiError(c, 404, 'not_found', 'No such route.'));

  // Before authentication, so by IP. The per-user limits are mounted inside each
  // router, after it knows who is calling.
  app.use('/api/*', rateLimitIp);
  app.use('/api/webhook/revenuecat', rateLimitWebhook);
  app.use('/api/health', rateLimitHealth);

  app.route('/api/household/invite', householdInvite);
  app.route('/api/household/notify-share', notifyShare);
  app.route('/api/webhook/revenuecat', syncSubscription);
  app.route('/api/subscription/refresh', subscriptionRefresh);
  app.route('/api/digest', pushDigest);
  app.route('/api/account', accountDelete);
  app.route('/api/health', health);

  return app;
}
