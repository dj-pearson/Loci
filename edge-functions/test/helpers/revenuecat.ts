import { vi } from 'vitest';

export interface StoredEntitlement {
  expires_date: string | null;
  grace_period_expires_date?: string | null;
}

/** What GET /v1/subscribers answers, per customer, for the time `fetch` stays stubbed. */
export function stubRevenueCat() {
  const customers: Record<string, Record<string, StoredEntitlement>> = {};
  const sandboxCustomers: typeof customers = {};
  const state = { status: 200, body: undefined as unknown, asked: [] as string[] };
  vi.stubGlobal('fetch', async (url: string, init: RequestInit) => {
    const headers = new Headers(init.headers);
    const id = decodeURIComponent(url.replace('https://api.revenuecat.com/v1/subscribers/', ''));
    state.asked.push(id);
    if (headers.get('authorization') !== `Bearer ${process.env.REVENUECAT_SECRET_API_KEY}`) {
      return new Response('{}', { status: 401 });
    }
    const from = headers.get('x-is-sandbox') === 'true' ? sandboxCustomers : customers;
    return Response.json(state.body ?? { subscriber: { entitlements: from[id] ?? {} } }, {
      status: state.status,
    });
  });
  return { customers, sandboxCustomers, state };
}
