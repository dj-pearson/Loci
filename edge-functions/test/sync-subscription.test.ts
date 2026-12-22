import { createHmac } from 'node:crypto';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { captureLog, loadApp } from './helpers/app.js';
import { stubRevenueCat } from './helpers/revenuecat.js';
import { createSupabaseFake, fakeJwt, type SupabaseFake } from './helpers/supabase-fake.js';

const SECRET = 'webhook-secret';
const ALICE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const BOB = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const HOUR = 3_600_000;
const ALICE_TOKEN = fakeJwt({ sub: ALICE });

let fake: SupabaseFake;
let logs: string[];
let store: ReturnType<typeof stubRevenueCat>;
let post: Awaited<ReturnType<typeof loadApp>>['post'];

/** apply_revenuecat_event as 016 defines it, so ordering can be tested end to end here too. */
function applyEvent(tables: SupabaseFake['tables']) {
  const seen = new Set<unknown>();
  return (args: Record<string, unknown>) => {
    const ids = args.p_app_user_ids as string[];
    const user = ids.map((id) => tables.users.find((u) => u.auth_id === id)).find(Boolean);
    if (!user) return { status: 'unmatched', user_id: null };
    if (seen.has(args.p_event_id)) return { status: 'duplicate' };
    seen.add(args.p_event_id);
    const at = args.p_event_timestamp_ms as number;
    if (at < ((user.at as number) ?? 0)) return { status: 'stale' };
    Object.assign(user, { subscription_tier: args.p_tier, at });
    return { status: 'applied' };
  };
}

/** sync_subscription_tier as 017 defines it. */
function syncTier(tables: SupabaseFake['tables']) {
  return ({ p_auth_id, p_tier, p_checked_at }: Record<string, unknown>) => {
    const user = tables.users.find((u) => u.auth_id === p_auth_id);
    if (!user) return null;
    const at = Date.parse(p_checked_at as string);
    if (user.subscription_tier !== p_tier && at >= ((user.at as number) ?? 0)) {
      Object.assign(user, { subscription_tier: p_tier, at });
    }
    return user.subscription_tier;
  };
}

const LIFETIME = { expires_date: null };
const UNTIL_NEXT_MONTH = { expires_date: new Date(Date.now() + 720 * HOUR).toISOString() };
const ENDED = { expires_date: new Date(Date.now() - HOUR).toISOString() };

beforeEach(async () => {
  process.env.REVENUECAT_WEBHOOK_SECRET = SECRET;
  process.env.REVENUECAT_SECRET_API_KEY = 'sk_test';
  store = stubRevenueCat();
  logs = captureLog();
  const tables: SupabaseFake['tables'] = {
    users: [
      { id: 'alice', auth_id: ALICE, subscription_tier: 'free' },
      { id: 'bob', auth_id: BOB, subscription_tier: 'free' },
    ],
  };
  fake = createSupabaseFake({
    tables,
    tokens: { [ALICE_TOKEN]: { id: ALICE } },
    rpc: {
      apply_revenuecat_event: applyEvent(tables),
      apply_revenuecat_transfer: () => ({ status: 'applied' }),
      sync_subscription_tier: syncTier(tables),
    },
  });
  ({ post } = await loadApp(fake));
});

afterEach(() => {
  delete process.env.REVENUECAT_WEBHOOK_SECRET;
  delete process.env.REVENUECAT_WEBHOOK_SIGNING_SECRET;
  delete process.env.REVENUECAT_SECRET_API_KEY;
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
});

let nextId = 0;
const event = (overrides: Record<string, unknown> = {}) => ({
  api_version: '1.0',
  event: {
    id: `evt-${++nextId}`,
    type: 'INITIAL_PURCHASE',
    app_user_id: ALICE,
    entitlement_ids: ['premium'],
    event_timestamp_ms: Date.now(),
    expiration_at_ms: Date.now() + 720 * HOUR,
    ...overrides,
  },
});
const send = (body: unknown, headers: Record<string, string> = { authorization: SECRET }) =>
  post('/api/webhook/revenuecat', body, headers);
const statusOf = async (body: unknown) => {
  const response = await send(body);
  expect(response.status).toBe(200);
  return ((await response.json()) as { status: string }).status;
};
const tierOf = (id: string) => fake.tables.users.find((u) => u.auth_id === id)?.subscription_tier;

describe('authentication', () => {
  it('accepts the configured Authorization header', async () => {
    expect(await statusOf(event())).toBe('applied');
    expect(tierOf(ALICE)).toBe('premium');
  });

  it.each([
    ['missing', {}],
    ['wrong', { authorization: 'nope' }],
    ['prefixed', { authorization: `Bearer ${SECRET}` }],
    ['the old signature header only', { 'X-RevenueCat-Signature': 'a'.repeat(64) }],
  ])('rejects a request whose header is %s', async (_name, headers) => {
    const response = await send(event(), headers as Record<string, string>);
    expect(response.status).toBe(401);
    await expect(response.json()).resolves.toMatchObject({ error: 'unauthorized' });
    expect(fake.rpcCalls).toEqual([]);
  });

  it('rejects everything while the secret is unset', async () => {
    delete process.env.REVENUECAT_WEBHOOK_SECRET;
    expect((await send(event(), { authorization: '' })).status).toBe(401);
    expect((await send(event(), { authorization: 'undefined' })).status).toBe(401);
  });
});

describe('signature, when a signing secret is configured', () => {
  const body = JSON.stringify(event());
  const sign = (at: number, text = body, key = 'signing') =>
    `t=${at},v1=${createHmac('sha256', key).update(`${at}.${text}`).digest('hex')}`;
  const now = () => Math.floor(Date.now() / 1000);
  const signed = (signature?: string) =>
    send(body, {
      authorization: SECRET,
      ...(signature ? { 'X-RevenueCat-Webhook-Signature': signature } : {}),
    });

  beforeEach(() => {
    process.env.REVENUECAT_WEBHOOK_SIGNING_SECRET = 'signing';
  });

  it('accepts a fresh signature', async () => {
    expect((await signed(sign(now()))).status).toBe(200);
  });

  it('rejects a missing, forged, tampered or old one', async () => {
    expect((await signed()).status).toBe(401);
    expect((await signed('garbage')).status).toBe(401);
    expect((await signed(sign(now(), body, 'other-key'))).status).toBe(401);
    expect((await signed(sign(now(), `${body} `))).status).toBe(401);
    expect((await signed(sign(now() - 600))).status).toBe(401);
    expect(fake.rpcCalls).toEqual([]);
  });
});

describe('ordering', () => {
  it('applies a first delivery that is an hour old', async () => {
    expect(await statusOf(event({ event_timestamp_ms: Date.now() - HOUR }))).toBe('applied');
    expect(tierOf(ALICE)).toBe('premium');
  });

  it('applies the same event once', async () => {
    const body = event();
    expect(await statusOf(body)).toBe('applied');
    expect(await statusOf(body)).toBe('duplicate');
  });

  it('does not let an older expiration undo a newer renewal', async () => {
    expect(await statusOf(event({ type: 'RENEWAL' }))).toBe('applied');
    const late = event({
      type: 'EXPIRATION',
      event_timestamp_ms: Date.now() - HOUR,
      expiration_at_ms: Date.now() - HOUR,
    });
    expect(await statusOf(late)).toBe('stale');
    expect(tierOf(ALICE)).toBe('premium');
  });
});

describe('tiers', () => {
  it.each([
    'INITIAL_PURCHASE',
    'RENEWAL',
    'NON_RENEWING_PURCHASE',
    'UNCANCELLATION',
    'SUBSCRIPTION_EXTENDED',
    'TEMPORARY_ENTITLEMENT_GRANT',
    'REFUND_REVERSED',
  ])('%s grants the named entitlement', async (type) => {
    expect(await statusOf(event({ type, entitlement_ids: ['premium', 'family'] }))).toBe('applied');
    expect(tierOf(ALICE)).toBe('family');
  });

  it.each(['TEST', 'BILLING_ISSUE', 'PRODUCT_CHANGE', 'SUBSCRIPTION_PAUSED', 'SOMETHING_NEW'])(
    '%s is acknowledged and changes nothing',
    async (type) => {
      expect(await statusOf(event({ type }))).toBe('ignored');
      expect(fake.rpcCalls).toEqual([]);
    }
  );

  it('keeps the plan after a cancellation until it expires', async () => {
    await statusOf(event());
    expect(await statusOf(event({ type: 'CANCELLATION' }))).toBe('ignored');
    expect(tierOf(ALICE)).toBe('premium');
    expect(
      await statusOf(event({ type: 'EXPIRATION', expiration_at_ms: Date.now() - 1000 }))
    ).toBe('applied');
    expect(tierOf(ALICE)).toBe('free');
  });

  it('ends the plan at once on a refund', async () => {
    await statusOf(event());
    await statusOf(event({ type: 'CANCELLATION', expiration_at_ms: Date.now() - 1000 }));
    expect(tierOf(ALICE)).toBe('free');
  });

  it('keeps Family when an earlier Premium purchase lapses', async () => {
    await statusOf(event({ entitlement_ids: ['family'] }));
    store.customers[ALICE] = { premium: ENDED, family: UNTIL_NEXT_MONTH };
    expect(await statusOf(event({ type: 'EXPIRATION' }))).toBe('applied');
    expect(tierOf(ALICE)).toBe('family');
  });

  it.each(['premium', 'family'])(
    'keeps %s for life when the subscription to the same plan runs out',
    async (plan) => {
      await statusOf(event({ entitlement_ids: [plan] }));
      await statusOf(event({ type: 'NON_RENEWING_PURCHASE', entitlement_ids: [plan] }));
      store.customers[ALICE] = { [plan]: LIFETIME };
      await statusOf(event({ type: 'EXPIRATION', entitlement_ids: [plan] }));
      expect(tierOf(ALICE)).toBe(plan);
    }
  );

  it('falls back to Premium when Family ends and Premium is still paid', async () => {
    await statusOf(event({ entitlement_ids: ['family'] }));
    store.customers[ALICE] = { premium: UNTIL_NEXT_MONTH, family: ENDED };
    await statusOf(event({ type: 'EXPIRATION', entitlement_ids: ['family'] }));
    expect(tierOf(ALICE)).toBe('premium');
  });

  it('does not lower Family for life when a Premium subscription renews', async () => {
    await statusOf(event({ entitlement_ids: ['family'] }));
    store.customers[ALICE] = { premium: UNTIL_NEXT_MONTH, family: LIFETIME };
    await statusOf(event({ type: 'RENEWAL' }));
    expect(tierOf(ALICE)).toBe('family');
  });

  it('lowers Family once it has ended and a Premium renewal follows', async () => {
    await statusOf(event({ entitlement_ids: ['family'] }));
    store.customers[ALICE] = { premium: UNTIL_NEXT_MONTH, family: ENDED };
    await statusOf(event({ type: 'RENEWAL' }));
    expect(tierOf(ALICE)).toBe('premium');
  });

  it('counts a billing grace period, and what App Review buys in the sandbox', async () => {
    await statusOf(event());
    store.sandboxCustomers[ALICE] = {
      premium: {
        ...ENDED,
        grace_period_expires_date: UNTIL_NEXT_MONTH.expires_date,
      },
    };
    await statusOf(event({ type: 'EXPIRATION' }));
    expect(tierOf(ALICE)).toBe('premium');
  });

  it.each([[null], [[]], [['mystery']]])(
    'does not take a plan away for a purchase naming %j',
    async (ids) => {
      await statusOf(event());
      expect(await statusOf(event({ type: 'RENEWAL', entitlement_ids: ids }))).toBe('ignored');
      expect(tierOf(ALICE)).toBe('premium');
    }
  );
});

describe('matching a customer', () => {
  it('lowercases the id iOS may send', async () => {
    expect(await statusOf(event({ app_user_id: ALICE.toUpperCase() }))).toBe('applied');
  });

  it('falls back to the aliases when the id is anonymous', async () => {
    const body = event({ app_user_id: '$RCAnonymousID:1', aliases: ['$RCAnonymousID:1', BOB] });
    expect(await statusOf(body)).toBe('applied');
    expect(tierOf(BOB)).toBe('premium');
  });

  it('answers 200 and warns when nobody matches', async () => {
    expect(await statusOf(event({ app_user_id: '$RCAnonymousID:1' }))).toBe('unmatched');
    expect(
      await statusOf(event({ app_user_id: 'cccccccc-cccc-4ccc-8ccc-cccccccccccc' }))
    ).toBe('unmatched');
    expect(logs.filter((l) => l.includes('"warn"') && l.includes('unmatched'))).toHaveLength(2);
  });

  it('moves a plan on TRANSFER, which has no app_user_id', async () => {
    const body = event({
      type: 'TRANSFER',
      app_user_id: undefined,
      transferred_from: ['$RCAnonymousID:1', ALICE.toUpperCase()],
      transferred_to: [BOB],
    });
    expect(await statusOf(body)).toBe('applied');
    expect(fake.rpcCalls[0].args).toMatchObject({ p_from: [ALICE], p_to: [BOB] });
  });

  it('gives a plan that comes from an anonymous customer', async () => {
    store.customers[BOB] = { family: LIFETIME };
    await statusOf(
      event({
        type: 'TRANSFER',
        app_user_id: undefined,
        transferred_from: ['$RCAnonymousID:1'],
        transferred_to: [BOB],
      })
    );
    expect(tierOf(BOB)).toBe('family');
  });
});

describe('failures', () => {
  it.each([
    ['not JSON', '{nope'],
    ['an empty object', {}],
    ['an array', []],
    ['a null event', { event: null }],
    ['an event without an id', event({ id: undefined })],
    ['an event without a type', event({ type: undefined })],
    ['an event without a timestamp', event({ event_timestamp_ms: undefined })],
  ])('answers 400 to %s', async (_name, body) => {
    const response = await send(body);
    expect(response.status).toBe(400);
    await expect(response.json()).resolves.toMatchObject({ error: 'invalid_request' });
  });

  it.each([
    ['RevenueCat fails', () => void (store.state.status = 503)],
    ['the answer has another shape', () => void (store.state.body = { message: 'hello' })],
    ['no key is set', () => void delete process.env.REVENUECAT_SECRET_API_KEY],
  ])('takes nothing away when %s, and asks for redelivery', async (_name, breakIt) => {
    await statusOf(event());
    breakIt();
    for (const type of ['EXPIRATION', 'TRANSFER']) {
      const response = await send(event({ type, transferred_from: [ALICE], transferred_to: [BOB] }));
      expect(response.status).toBe(500);
    }
    expect(tierOf(ALICE)).toBe('premium');
    expect(fake.rpcCalls).toHaveLength(1);
  });

  it('answers 500 when the database fails, so RevenueCat retries', async () => {
    fake.fail('rpc.apply_revenuecat_event', { message: 'connection refused' });
    const body = event();
    const response = await send(body);
    expect(response.status).toBe(500);
    expect(await response.text()).not.toContain('refused');
    expect(await statusOf(body)).toBe('applied');
  });
});

describe('POST /api/subscription/refresh', () => {
  const refresh = (headers: Record<string, string> = { authorization: `Bearer ${ALICE_TOKEN}` }) =>
    post('/api/subscription/refresh', undefined, headers);

  it('stores a plan that was bought before the account existed', async () => {
    const bought = event({ app_user_id: '$RCAnonymousID:1', entitlement_ids: ['family'] });
    expect(await statusOf(bought)).toBe('unmatched');
    expect(tierOf(ALICE)).toBe('free');

    // Signing in attached the anonymous customer to the account.
    store.customers[ALICE] = { family: LIFETIME };
    const response = await refresh();
    expect(response.status).toBe(200);
    await expect(response.json()).resolves.toEqual({ tier: 'family' });
    expect(tierOf(ALICE)).toBe('family');
    expect(store.state.asked).toEqual([ALICE]);
  });

  it('stores free when nothing is active', async () => {
    await statusOf(event());
    fake.tables.users[0].at = 0;
    store.customers[ALICE] = { premium: ENDED };
    await expect((await refresh()).json()).resolves.toEqual({ tier: 'free' });
  });

  it('needs a session', async () => {
    expect((await refresh({})).status).toBe(401);
    expect(store.state.asked).toEqual([]);
  });

  it('answers 503 and keeps the plan when RevenueCat cannot say', async () => {
    await statusOf(event());
    store.state.status = 500;
    const response = await refresh();
    expect(response.status).toBe(503);
    await expect(response.json()).resolves.toMatchObject({ error: 'store_unavailable' });
    expect(tierOf(ALICE)).toBe('premium');
  });
});
