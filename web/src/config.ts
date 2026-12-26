import { resolveStoreLinks } from './lib/store-links';

export const SITE_URL = 'https://lociate.app';
export const CONTACT_EMAIL = 'hello@lociate.app';

export const stores = resolveStoreLinks(
  import.meta.env.PUBLIC_APP_STORE_ID,
  import.meta.env.PUBLIC_PLAY_STORE_URL
);

/** Prices in USD. Keep in step with App Store Connect and Play Console. */
export const PRICES = {
  premium: { month: '3.99', year: '29.99' },
  family: { month: '5.99', year: '44.99' },
} as const;

/** Limits the apps enforce (AppConstants on both platforms). */
export const LIMITS = {
  freeNotes: 10,
  recordingMinutes: 5,
  radiusMeters: 100,
  householdMembers: 6,
} as const;

export function mailto(subject: string, body?: string): string {
  const query = [`subject=${encodeURIComponent(subject)}`];
  if (body) query.push(`body=${encodeURIComponent(body)}`);
  return `mailto:${CONTACT_EMAIL}?${query.join('&')}`;
}
