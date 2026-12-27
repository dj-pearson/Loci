import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { captureLog, loadApp } from './helpers/app.js';
import { createSupabaseFake, type SupabaseFake } from './helpers/supabase-fake.js';

const OWNER = '00000000-0000-4000-8000-000000000001';
const GUEST = '00000000-0000-4000-8000-000000000002';
const HOME = '00000000-0000-4000-8000-00000000000a';
const LOCUS = '00000000-0000-4000-8000-00000000000B';
const HOUR = 3_600_000;

let fake: SupabaseFake;
let post: Awaited<ReturnType<typeof loadApp>>['post'];
let app: Awaited<ReturnType<typeof loadApp>>['app'];
let accept: Record<string, unknown>;
let claim: Record<string, unknown>;

beforeEach(async () => {
  captureLog();
  accept = { status: 'ok', household_id: HOME, household_name: 'Home', role: 'member' };
  claim = { status: 'claimed', author_name: 'Olive', recipients: [] };
  fake = createSupabaseFake({
    tables: {
      users: [
        { id: OWNER, auth_id: 'auth-owner', subscription_tier: 'family' },
        { id: GUEST, auth_id: 'auth-guest', subscription_tier: 'free' },
      ],
      households: [{ id: HOME, name: 'Home', owner_id: OWNER }],
      household_invites: [
        {
          household_id: HOME,
          code: 'ABC234',
          expires_at: new Date(Date.now() + HOUR).toISOString(),
        },
      ],
      household_members: [{ household_id: HOME, user_id: OWNER }],
    },
    tokens: {
      owner: { id: 'auth-owner' },
      guest: { id: 'auth-guest' },
      ghost: { id: 'auth-ghost' },
    },
    rpc: {
      accept_household_invite: () => accept,
      claim_share_notification: () => claim,
    },
  });
  ({ post, app } = await loadApp(fake));
});
afterEach(() => vi.restoreAllMocks());

async function call(path: string, who: string | null, body?: unknown) {
  const headers: Record<string, string> = who ? { authorization: `Bearer ${who}` } : {};
  const response = await post(`/api/household/${path}`, body, headers);
  return { status: response.status, body: (await response.json()) as Record<string, unknown> };
}
const invite = () => fake.tables.household_invites[0];

describe('authentication', () => {
  it('answers the contract codes for a bad token, a missing profile and an outage', async () => {
    expect(await call('invite/validate', null, {})).toMatchObject({
      status: 401,
      body: { error: 'unauthorized' },
    });
    expect((await call('invite/validate', 'stolen', {})).status).toBe(401);
    expect(await call('invite/validate', 'ghost', {})).toMatchObject({
      status: 404,
      body: { error: 'profile_not_found' },
    });
    // Signing people out because GoTrue restarted would be worse than an error.
    fake.fail('getUser', { message: 'fetch failed', status: 0 });
    expect(await call('invite/validate', 'guest', {})).toMatchObject({
      status: 500,
      body: { error: 'internal_error' },
    });
  });
});

describe('invalid bodies', () => {
  it.each(['invite/generate', 'invite/revoke', 'invite/validate', 'invite/accept', 'notify-share'])(
    '%s answers 400 to malformed JSON, a non-object and a missing field',
    async (path) => {
      for (const body of ['{oops', '', '[]', 'null', {}]) {
        expect(await call(path, 'owner', body), String(body)).toMatchObject({
          status: 400,
          body: { error: 'invalid_request', message: expect.any(String) },
        });
      }
    }
  );
});

describe('generate and revoke', () => {
  it('issues a readable code valid for 48 hours', async () => {
    const { status, body } = await call('invite/generate', 'owner', { householdId: HOME });
    expect(status).toBe(200);
    expect(body.code).toMatch(/^[A-HJ-NP-Z2-9]{6}$/);
    expect(Date.parse(String(body.expiresAt)) - Date.now()).toBeGreaterThan(47.9 * HOUR);
    expect(fake.tables.household_invites).toEqual([
      { household_id: HOME, code: body.code, expires_at: body.expiresAt },
    ]);
    // Members read households; the code is not on it.
    expect(Object.keys(fake.tables.households[0])).toEqual(['id', 'name', 'owner_id']);
  });

  it('draws again when the code is taken', async () => {
    fake.fail('household_invites.upsert', { message: 'duplicate key', code: '23505' }, 2);
    expect((await call('invite/generate', 'owner', { householdId: HOME })).status).toBe(200);
  });

  it('does not use Math.random', async () => {
    const random = vi.spyOn(Math, 'random');
    const { generateInviteCode } = await import('../src/routes/household-invite.js');
    expect(new Set(Array.from({ length: 200 }, generateInviteCode)).size).toBe(200);
    expect(random).not.toHaveBeenCalled();
  });

  it('revokes', async () => {
    expect(await call('invite/revoke', 'owner', { householdId: HOME })).toEqual({
      status: 200,
      body: { status: 'revoked' },
    });
    expect(fake.tables.household_invites).toEqual([]);
  });

  it.each(['invite/generate', 'invite/revoke'])('%s is for the owner', async (path) => {
    expect(await call(path, 'guest', { householdId: HOME })).toMatchObject({
      status: 403,
      body: { error: 'not_owner' },
    });
    expect(await call(path, 'owner', { householdId: LOCUS })).toMatchObject({
      status: 404,
      body: { error: 'household_not_found' },
    });
    expect(invite().code).toBe('ABC234');
  });
});

describe('validate', () => {
  const validate = (who = 'guest', code: string = 'ABC234') => call('invite/validate', who, { code });

  it('previews the household, whatever the case and spacing', async () => {
    expect(await validate('guest', ' abc234 ')).toEqual({
      status: 200,
      body: { valid: true, householdId: HOME, householdName: 'Home', memberCount: 1 },
    });
  });

  it('is fine for someone already in it, even when the code expired', async () => {
    invite().expires_at = null;
    expect((await validate('owner')).status).toBe(200);
  });

  it('names each reason a code cannot be used', async () => {
    expect(await validate('guest', 'ZZZ999')).toMatchObject({ status: 404, body: { error: 'invalid_code' } });
    expect(await validate('guest', 'what?')).toMatchObject({ status: 404, body: { error: 'invalid_code' } });

    fake.tables.users[0].subscription_tier = 'free';
    expect(await validate()).toMatchObject({ status: 409, body: { error: 'owner_plan_inactive' } });
    fake.tables.users[0].subscription_tier = 'family';
  });

  it('reports full, another household and expiry', async () => {
    for (let i = 0; i < 5; i++) {
      fake.tables.household_members.push({ household_id: HOME, user_id: `m${i}` });
    }
    expect(await validate()).toMatchObject({ status: 409, body: { error: 'full' } });
    fake.tables.household_members.push({ household_id: 'elsewhere', user_id: GUEST });
    expect(await validate()).toMatchObject({ status: 409, body: { error: 'already_in_household' } });
    invite().expires_at = new Date(Date.now() - 1).toISOString();
    expect(await validate()).toMatchObject({ status: 410, body: { error: 'expired' } });
  });
});

describe('guessing', () => {
  /** A request as it arrives through Kong, from the client address `ip`. */
  const fromIp = (ip: string, path: string, who: string | null, body: unknown) =>
    app.request(
      `/api/household/${path}`,
      {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          'x-forwarded-for': `${ip}, 172.18.0.3`,
          ...(who ? { authorization: `Bearer ${who}` } : {}),
        },
        body: JSON.stringify(body),
      },
      { incoming: { socket: { remoteAddress: '172.18.0.4' } } }
    );

  it('limits each address before it signs in', async () => {
    for (let i = 0; i < 20; i++) {
      expect((await fromIp('198.51.100.5', 'invite/validate', null, {})).status).toBe(401);
    }
    expect((await fromIp('198.51.100.5', 'invite/validate', null, {})).status).toBe(429);
    expect((await fromIp('198.51.100.6', 'invite/validate', null, {})).status).toBe(401);
  });

  it('counts wrong codes, and only wrong codes', async () => {
    for (let i = 0; i < 2; i++) {
      expect((await fromIp('198.51.100.7', 'invite/validate', 'guest', { code: 'ZZZ999' })).status).toBe(404);
      expect((await fromIp('198.51.100.7', 'invite/validate', 'owner', { code: 'ABC234' })).status).toBe(200);
    }
    const { INVITE_MISS_LIMITS } = await import('../src/middleware/rate-limit.js');
    expect(INVITE_MISS_LIMITS.perIp).toBeGreaterThan(2);
  });
});

describe('accept', () => {
  it('joins through the database function', async () => {
    expect(await call('invite/accept', 'guest', { code: 'abc234' })).toEqual({
      status: 200,
      body: { householdId: HOME, householdName: 'Home', role: 'member' },
    });
    expect(fake.rpcCalls).toEqual([
      { name: 'accept_household_invite', args: { p_code: 'ABC234', p_user_id: GUEST } },
    ]);
  });

  it.each([
    ['invalid_code', 404, 'invalid_code'],
    ['expired', 410, 'expired'],
    ['full', 409, 'full'],
    ['already_in_household', 409, 'already_in_household'],
    ['owner_plan_inactive', 409, 'owner_plan_inactive'],
    ['profile_missing', 404, 'profile_not_found'],
    ['something_else', 500, 'internal_error'],
  ])('maps %s to %i %s', async (status, http, error) => {
    accept = { status };
    expect(await call('invite/accept', 'guest', { code: 'ABC234' })).toMatchObject({
      status: http,
      body: { error },
    });
  });
});

describe('notify-share', () => {
  const pushes = vi.fn();
  const PHONE = { platform: 'ios', token: 'ios-1' };
  const IPAD = { platform: 'ios', token: 'ios-2' };
  beforeEach(async () => {
    pushes.mockReset().mockResolvedValue({ delivered: [PHONE], invalid: [], failed: [] });
    vi.doMock('../src/lib/push.js', async (original) => ({
      ...(await original<typeof import('../src/lib/push.js')>()),
      dispatchPush: pushes,
    }));
    ({ post } = await loadApp(fake));
    claim.recipients = [{ user_id: GUEST, devices: [PHONE, IPAD] }];
    fake.tables.push_devices = [{ ...PHONE }, { ...IPAD }];
  });
  afterEach(() => void vi.doUnmock('../src/lib/push.js'));

  it('tells the others who shared, and nothing about the note', async () => {
    expect(await call('notify-share', 'owner', { locusId: LOCUS })).toEqual({
      status: 200,
      body: { status: 'sent' },
    });
    expect(fake.rpcCalls[0].args).toEqual({ p_locus_id: LOCUS, p_user_id: OWNER });
    expect(pushes).toHaveBeenCalledTimes(1);
    expect(pushes.mock.calls[0][0]).toEqual({ userId: GUEST, devices: [PHONE, IPAD] });
    expect(pushes.mock.calls[0][1]).toMatchObject({
      body: 'Olive shared a note with your household.',
      locusId: LOCUS.toLowerCase(),
    });
    // APNs rejects a longer collapse id.
    expect(pushes.mock.calls[0][1].collapseId.length).toBeLessThanOrEqual(64);
  });

  it.each([
    ['not_author', 403, { error: 'not_author' }],
    ['not_found', 404, { error: 'not_found' }],
    ['not_shared', 409, { error: 'not_shared' }],
    ['already_sent', 200, { status: 'already_sent' }],
  ])('sends nothing on %s', async (status, http, body) => {
    claim = { status };
    expect(await call('notify-share', 'guest', { locusId: LOCUS })).toMatchObject({
      status: http,
      body,
    });
    expect(pushes).not.toHaveBeenCalled();
  });

  it('forgets the phone the platform says is gone, and only that one', async () => {
    pushes.mockResolvedValue({ delivered: [IPAD], invalid: [PHONE], failed: [] });
    await call('notify-share', 'owner', { locusId: LOCUS });
    expect(fake.tables.push_devices).toEqual([IPAD]);
  });
});
