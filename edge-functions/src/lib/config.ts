import { log } from './logger.js';
import { readApnsConfig } from './apns.js';
import { readFcmConfig } from './fcm.js';
import { appleSecretStatus } from './apple-revoke.js';

/** Refuses to start without what every request needs, and names what is off. */
export function checkConfig(): void {
  const production = process.env.NODE_ENV === 'production';
  const required = [
    'SUPABASE_URL',
    'SUPABASE_SERVICE_KEY',
    // App Store guideline 5.1.1(v): deleting an account revokes its Apple grant.
    ...(production ? ['APPLE_CLIENT_ID', 'APPLE_SECRET'] : []),
  ].filter((name) => !process.env[name]);
  if (required.length) throw new Error(`Missing ${required.join(', ')}`);

  const apple = appleSecretStatus();
  if (apple.error && apple.status !== 'skipped') {
    log[apple.status === 'unhealthy' ? 'error' : 'warn']('apple grant revocation', {
      problem: apple.error,
    });
  }
  // Every replica would count on its own, so each limit would be worth N times its value.
  if (production && !process.env.REDIS_URL) {
    log.error('REDIS_URL is not set: rate limits are counted per process');
  }

  const missing = (...names: string[]) => names.filter((name) => !process.env[name]);
  const off: Array<[string, string[]]> = [
    ['subscription webhook', missing('REVENUECAT_WEBHOOK_SECRET')],
    ['subscription lookup', missing('REVENUECAT_SECRET_API_KEY')],
    ['iOS push', readApnsConfig() ? [] : missing('APNS_KEY_P8', 'APNS_KEY_ID', 'APNS_TEAM_ID')],
    ['Android push', readFcmConfig() ? [] : ['FCM_SERVICE_ACCOUNT_JSON']],
    ['Apple grant revocation', missing('APPLE_CLIENT_ID', 'APPLE_SECRET')],
    ['manual job runs', missing('INTERNAL_JOB_TOKEN')],
    ['shared rate limits', missing('REDIS_URL')],
    ['error reporting', missing('SENTRY_DSN')],
  ];
  for (const [feature, variables] of off) {
    if (variables.length) log.warn('feature is off', { feature, missing: variables });
  }
}
