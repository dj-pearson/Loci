import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { captureLog, loadApp } from './helpers/app.js';
import { createSupabaseFake, fakeJwt, type FakeOptions } from './helpers/supabase-fake.js';

const AUTH_ID = '11111111-1111-4111-8111-111111111111';
const USER_ID = '22222222-2222-4222-8222-222222222222';
const OTHER_ID = '33333333-3333-4333-8333-333333333333';
const EMAIL = 'Pat@example.com';
const minutesAgo = (minutes: number) => Date.now() - minutes * 60_000;

const nowSeconds = () => Math.floor(Date.now() / 1000);
const token = (amrAgeMinutes?: number) =>
  fakeJwt({
    sub: AUTH_ID,
    iat: nowSeconds(),
    ...(amrAgeMinutes === undefined
      ? {}
      : { amr: [{ method: 'password', timestamp: Math.floor(minutesAgo(amrAgeMinutes) / 1000) }] }),
  });

async function setup(options: FakeOptions & { jwt?: string; lastSignIn?: number } = {}) {
  const jwt = options.jwt ?? token();
  const fake = createSupabaseFake({
    tables: {
      users: [
        { id: USER_ID, auth_id: AUTH_ID },
        { id: OTHER_ID, auth_id: 'someone-else' },
      ],
      loci: [
        { id: 'l1', user_id: USER_ID },
        { id: 'l2', user_id: OTHER_ID },
      ],
      households: [{ id: 'h1', owner_id: USER_ID }],
      household_members: [{ id: 'm1', household_id: 'h1', user_id: USER_ID }],
      login_attempts: [{ email: 'pat@example.com' }, { email: 'other@example.com' }],
    },
    objects: [`${USER_ID}/a.m4a`, `${USER_ID}/b.m4a`, `${OTHER_ID}/c.m4a`],
    tokens: {
      [jwt]: {
        id: AUTH_ID,
        email: EMAIL,
        last_sign_in_at: new Date(options.lastSignIn ?? minutesAgo(1)).toISOString(),
      },
    },
    rpc: {
      // Wrong before deleteUser: GoTrue writes one more record then.
      delete_auth_audit_entries: () =>
        fake.client.auth.admin.deleteUser.mock.calls.length ? 3 : expect.fail('called too early'),
    },
    ...options,
  });
  const { post } = await loadApp(fake);
  const remove = (body?: unknown) =>
    post('/api/account/delete', body, { authorization: `Bearer ${jwt}` });
  return { fake, remove };
}

let logs: string[];
beforeEach(() => {
  logs = captureLog();
});
afterEach(() => {
  vi.restoreAllMocks();
  vi.unstubAllGlobals();
  delete process.env.APPLE_CLIENT_ID;
  delete process.env.APPLE_SECRET;
});

describe('POST /api/account/delete', () => {
  it('removes everything of the caller and nothing of anyone else', async () => {
    const { fake, remove } = await setup();

    const response = await remove();

    expect(response.status).toBe(200);
    await expect(response.json()).resolves.toEqual({ success: true });
    expect(fake.tables.users).toEqual([{ id: OTHER_ID, auth_id: 'someone-else' }]);
    expect(fake.tables.loci).toEqual([{ id: 'l2', user_id: OTHER_ID }]);
    expect(fake.tables.households).toEqual([]);
    expect(fake.tables.household_members).toEqual([]);
    expect(fake.tables.login_attempts).toEqual([{ email: 'other@example.com' }]);
    expect([...fake.objects]).toEqual([`${OTHER_ID}/c.m4a`]);
  });

  it('removes the sign-in records once the account is gone', async () => {
    const { fake, remove } = await setup();
    expect((await remove()).status).toBe(200);
    expect(fake.rpcCalls).toEqual([
      { name: 'delete_auth_audit_entries', args: { p_auth_id: AUTH_ID, p_email: EMAIL } },
    ]);
  });

  it('still reports success when those records fail, because the account is gone', async () => {
    const { fake, remove } = await setup();
    fake.fail('rpc.delete_auth_audit_entries', { message: 'timeout' });
    expect((await remove()).status).toBe(200);
    expect(logs.join()).toContain('sign-in records not removed yet');
  });

  it('removes audio beyond the first storage page', async () => {
    const { fake, remove } = await setup({
      objects: Array.from({ length: 250 }, (_, i) => `${USER_ID}/${i}.m4a`),
    });

    expect((await remove()).status).toBe(200);
    expect(fake.objects.size).toBe(0);
  });

  it('can be repeated with the same token after the auth step fails', async () => {
    const { fake, remove } = await setup();
    fake.fail('deleteUser', { message: 'database is locked', status: 500 });

    const first = await remove();
    expect(first.status).toBe(500);
    // The profile has to survive the failure, or the account is stranded.
    expect(fake.tables.users).toHaveLength(2);

    expect((await remove()).status).toBe(200);
    expect(fake.tables.users).toHaveLength(1);
    expect(fake.tables.loci).toHaveLength(1);
  });

  it('completes when the profile row is already gone', async () => {
    const { fake, remove } = await setup({ tables: { users: [] } });

    expect((await remove()).status).toBe(200);
    expect(fake.client.auth.admin.deleteUser).toHaveBeenCalledWith(AUTH_ID);
  });

  it('treats an already deleted auth user as done', async () => {
    const { fake, remove } = await setup();
    fake.fail('deleteUser', { message: 'User not found', status: 404 });
    expect((await remove()).status).toBe(200);
  });

  it.each([
    'users.select',
    'storage.list',
    'storage.remove',
    'login_attempts.delete',
  ])('does not touch the auth user when %s fails', async (step) => {
    const { fake, remove } = await setup();
    fake.fail(step, { message: `boom for ${EMAIL}` });

    const response = await remove();

    expect(response.status).toBe(500);
    const text = await response.text();
    expect(JSON.parse(text).error).toBe('internal_error');
    expect(text).toContain(response.headers.get('x-request-id'));
    expect(text).not.toContain('boom');
    expect(fake.client.auth.admin.deleteUser).not.toHaveBeenCalled();
    expect(logs.join()).toContain('boom');
    expect(logs.join()).not.toContain(EMAIL);
  });

  it('gives up rather than looping when storage removes nothing', async () => {
    const { fake, remove } = await setup();
    fake.client.storage.from = () => ({
      list: async () => ({ data: [{ name: 'stuck.m4a', id: 'x' }], error: null }),
      remove: async () => ({ data: [], error: null }),
    });
    expect((await remove()).status).toBe(500);
    expect(fake.client.auth.admin.deleteUser).not.toHaveBeenCalled();
  });

  it('removes audio in folders at any depth', async () => {
    const { fake, remove } = await setup({
      objects: [
        `${USER_ID}/a.m4a`,
        `${USER_ID}/sub/b.m4a`,
        `${USER_ID}/sub/deeper/c.m4a`,
        ...Array.from({ length: 150 }, (_, i) => `${USER_ID}/many/${i}.m4a`),
        `${OTHER_ID}/sub/d.m4a`,
      ],
    });

    expect((await remove()).status).toBe(200);
    expect([...fake.objects]).toEqual([`${OTHER_ID}/sub/d.m4a`]);
    expect(fake.client.auth.admin.deleteUser).toHaveBeenCalledWith(AUTH_ID);
  });

  it('completes for someone who never recorded anything', async () => {
    const { fake, remove } = await setup({ objects: [`${OTHER_ID}/c.m4a`] });
    expect((await remove()).status).toBe(200);
    expect(fake.objects.size).toBe(1);
  });

  it('treats a folder that lists empty as done', async () => {
    const { fake, remove } = await setup();
    const listed: string[] = [];
    fake.client.storage.from = () => ({
      list: async (prefix: string) => {
        listed.push(prefix);
        return { data: prefix === USER_ID ? [{ name: 'empty', id: null }] : [], error: null };
      },
      remove: async () => expect.fail('nothing to remove'),
    });
    expect((await remove()).status).toBe(200);
    expect(listed).toEqual([USER_ID, `${USER_ID}/empty`]);
  });
});

describe('recent sign-in', () => {
  it('refuses a session whose sign-in is old, though the token is new', async () => {
    const { fake, remove } = await setup({ jwt: token(60), lastSignIn: minutesAgo(60) });

    const response = await remove();

    expect(response.status).toBe(403);
    await expect(response.json()).resolves.toMatchObject({ error: 'reauth_required' });
    expect(fake.tables.users).toHaveLength(2);
    expect(fake.objects.size).toBe(3);
  });

  it('accepts a recent amr entry when last_sign_in_at is old', async () => {
    const { remove } = await setup({ jwt: token(2), lastSignIn: minutesAgo(600) });
    expect((await remove()).status).toBe(200);
  });

  it('accepts a recent last_sign_in_at when the amr entry is old', async () => {
    const { remove } = await setup({ jwt: token(600), lastSignIn: minutesAgo(2) });
    expect((await remove()).status).toBe(200);
  });

  it('draws the line at 10 minutes', async () => {
    const { remove } = await setup({ lastSignIn: minutesAgo(10.1) });
    expect((await remove()).status).toBe(403);
  });
});

describe('Sign in with Apple', () => {
  const code = { appleAuthorizationCode: 'code-1' };

  it('exchanges the code and revokes the grant', async () => {
    process.env.APPLE_CLIENT_ID = 'app.lociate.ios';
    process.env.APPLE_SECRET = 'client-secret';
    const calls: Array<[string, URLSearchParams]> = [];
    vi.stubGlobal('fetch', async (url: string, init: RequestInit) => {
      calls.push([url, new URLSearchParams(String(init.body))]);
      return Response.json({ refresh_token: 'apple-refresh' });
    });
    const { remove } = await setup();

    expect((await remove(code)).status).toBe(200);
    expect(calls.map(([url]) => url)).toEqual([
      'https://appleid.apple.com/auth/token',
      'https://appleid.apple.com/auth/revoke',
    ]);
    expect(calls[0][1].get('code')).toBe('code-1');
    expect(calls[1][1].get('token')).toBe('apple-refresh');
    expect(calls[1][1].get('client_id')).toBe('app.lociate.ios');
  });

  it('still deletes the account when Apple refuses', async () => {
    process.env.APPLE_CLIENT_ID = 'app.lociate.ios';
    process.env.APPLE_SECRET = 'client-secret';
    vi.stubGlobal('fetch', async () => new Response('{}', { status: 400 }));
    const { fake, remove } = await setup();

    expect((await remove(code)).status).toBe(200);
    expect(fake.tables.users).toHaveLength(1);
    expect(logs.join()).toContain('apple grant not revoked');
  });

  it('rejects a code that is not a string', async () => {
    const { remove } = await setup();
    expect((await remove({ appleAuthorizationCode: 7 })).status).toBe(400);
  });
});
