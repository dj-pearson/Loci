/** Reads from RevenueCat which plans a customer has. An event only tells what one purchase did. */

export type Tier = 'free' | 'premium' | 'family';

const RANK: Record<Tier, number> = { free: 0, premium: 1, family: 2 };
const TIMEOUT_MS = 10_000;

export const higherTier = (a: Tier, b: Tier): Tier => (RANK[a] >= RANK[b] ? a : b);

/** The tier the entitlements name, or null when they name none we sell. */
export function tierFor(entitlementIds: unknown): Exclude<Tier, 'free'> | null {
  if (!Array.isArray(entitlementIds)) return null;
  if (entitlementIds.includes('family')) return 'family';
  if (entitlementIds.includes('premium')) return 'premium';
  return null;
}

interface Entitlement {
  /** Null for a lifetime purchase. */
  expires_date: string | null;
  grace_period_expires_date?: string | null;
}

async function activeEntitlements(appUserId: string, key: string, sandbox: boolean): Promise<string[]> {
  const response = await fetch(
    `https://api.revenuecat.com/v1/subscribers/${encodeURIComponent(appUserId)}`,
    {
      headers: {
        authorization: `Bearer ${key}`,
        ...(sandbox ? { 'x-is-sandbox': 'true' } : {}),
      },
      signal: AbortSignal.timeout(TIMEOUT_MS),
    }
  );
  if (!response.ok) throw new Error(`RevenueCat answered ${response.status}`);
  const body = (await response.json()) as {
    subscriber?: { entitlements?: Record<string, Entitlement> };
  };
  // An answer of another shape must not read as "no plan".
  const entitlements = body.subscriber?.entitlements;
  if (!entitlements) throw new Error('RevenueCat answered without entitlements');

  const isActive = ({ expires_date: end, grace_period_expires_date: grace }: Entitlement) =>
    end === null || [end, grace].some((date) => date && Date.parse(date) > Date.now());
  return Object.keys(entitlements).filter((id) => isActive(entitlements[id]));
}

/**
 * The highest plan the customer has now, over all their purchases. Throws when
 * RevenueCat cannot say, because guessing `free` would take a paid plan away.
 */
export async function lookUpTier(appUserId: string): Promise<Tier> {
  const key = process.env.REVENUECAT_SECRET_API_KEY;
  if (!key) throw new Error('REVENUECAT_SECRET_API_KEY is not set');
  // TestFlight and App Review buy in the sandbox, which the plain answer can leave out.
  return (
    tierFor(await activeEntitlements(appUserId, key, false)) ??
    tierFor(await activeEntitlements(appUserId, key, true)) ??
    'free'
  );
}
