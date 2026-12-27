import { log } from './logger.js';
import { readApnsConfig } from './apns.js';
import { readFcmConfig } from './fcm.js';

/** Refuses to start without what every request needs, and names what is off. */
export function checkConfig(): void {
  const required = ['SUPABASE_URL', 'SUPABASE_SERVICE_KEY'].filter((name) => !process.env[name]);
  if (required.length) throw new Error(`Missing ${required.join(', ')}`);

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
