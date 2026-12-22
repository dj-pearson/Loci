import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import type { ApnsRequest, ApnsResponse } from '../src/lib/apns.js';
import type { DispatchOptions, PushDevice } from '../src/lib/push.js';
import { captureLog, loadApp } from './helpers/app.js';
import { createSupabaseFake, type SupabaseFake } from './helpers/supabase-fake.js';

interface DigestRow {
  user_id: string;
  devices: PushDevice[];
  weekly_count: number;
  total_count: number;
  top_location: string | null;
}

let fake: SupabaseFake;
const ios = (token: string): PushDevice => ({ platform: 'ios', token });
const android = (token: string): PushDevice => ({ platform: 'android', token });
const tokensLeft = () => fake.tables.push_devices.map((device) => device.token);

/**
 * Who is due, and their counts, is SQL: weekly_digest_batch, tested in
 * backend/tests/60_server_jobs_test.sql. Here it serves the rows in id order.
 */
function digestFake(people: Array<Partial<DigestRow> & { user_id: string }>) {
  const rows = people.map((person) => ({
    devices: [],
    weekly_count: 2,
    total_count: 7,
    top_location: 'Main Street',
    ...person,
  }));
  return createSupabaseFake({
    tables: { push_devices: rows.flatMap((row) => row.devices.map((device) => ({ ...device }))) },
    rpc: {
      weekly_digest_batch: ({ p_after, p_limit }) =>
        rows.filter((row) => p_after === null || row.user_id > String(p_after)).slice(0, Number(p_limit)),
    },
  });
}

async function loadGenerateDigests() {
  await loadApp(fake);
  const { generateDigests } = await import('../src/routes/push-digest.js');
  return (push: DispatchOptions) => generateDigests({ push });
}

/** Wraps an APNs transport in the DispatchOptions shape the route now takes. */
function apnsOnly(
  transport: (request: ApnsRequest) => Promise<ApnsResponse>,
  extra: Record<string, unknown> = {}
) {
  return { apns: { config: apnsConfig, transport, ...extra }, fcm: { config: null } };
}

function transportReturning(responses: ApnsResponse[]) {
  const seen: ApnsRequest[] = [];
  let index = 0;
  return {
    seen,
    transport: async (request: ApnsRequest) => {
      seen.push(request);
      const response = responses[Math.min(index, responses.length - 1)];
      index += 1;
      return response;
    },
  };
}

const apnsConfig = {
  // A syntactically valid P-256 key generated once for the suite.
  keyP8: '',
  keyId: 'KEYID12345',
  teamId: 'TEAMID1234',
  topic: 'app.lociate.ios',
  host: 'https://api.sandbox.push.apple.com',
};

let rsaKey = '';

beforeEach(async () => {
  captureLog();
  const { generateKeyPairSync } = await import('node:crypto');
  const ec = generateKeyPairSync('ec', {
    namedCurve: 'prime256v1',
    privateKeyEncoding: { type: 'pkcs8', format: 'pem' },
    publicKeyEncoding: { type: 'spki', format: 'pem' },
  }) as unknown as { privateKey: string };
  apnsConfig.keyP8 = ec.privateKey;

  const rsa = generateKeyPairSync('rsa', {
    modulusLength: 2048,
    privateKeyEncoding: { type: 'pkcs8', format: 'pem' },
    publicKeyEncoding: { type: 'spki', format: 'pem' },
  }) as unknown as { privateKey: string };
  rsaKey = rsa.privateKey;
});

afterEach(() => {
  vi.restoreAllMocks();
  vi.resetModules();
});

describe('generateDigests', () => {
  it('sends one digest per eligible user and reports the count', async () => {
    fake = digestFake([{ user_id: 'u1', devices: [ios('tok-1')] }]);
    const { transport, seen } = transportReturning([{ status: 200, body: '' }]);
    const generateDigests = await loadGenerateDigests();

    const result = await generateDigests(apnsOnly(transport));

    expect(result).toEqual({ sent: 1, skipped: 0, invalidated: 0 });
    expect(seen).toHaveLength(1);
    expect(seen[0].path).toBe('/3/device/tok-1');
    expect(JSON.parse(seen[0].body).aps.alert).toEqual({
      title: 'Your week in Lociate',
      body: 'You saved 2 notes this week. You have 7 notes in all, most at Main Street.',
    });
  });

  it.each([
    [0, 3, null, 'You saved no notes this week. You have 3 notes in all.'],
    [1, 1, 'Cafe', 'You saved 1 note this week. You have 1 note in all.'],
  ])('words %i new of %i notes', async (weekly_count, total_count, top_location, expected) => {
    fake = digestFake([
      { user_id: 'u1', devices: [ios('tok-1')], weekly_count, total_count, top_location },
    ]);
    const { transport, seen } = transportReturning([{ status: 200, body: '' }]);
    const generateDigests = await loadGenerateDigests();
    await generateDigests(apnsOnly(transport));
    expect(JSON.parse(seen[0].body).aps.alert.body).toBe(expected);
  });

  it('reaches both iPhones of one person and counts one digest', async () => {
    fake = digestFake([{ user_id: 'u1', devices: [ios('phone'), ios('old-phone')] }]);
    const seen: string[] = [];
    const generateDigests = await loadGenerateDigests();
    const result = await generateDigests(
      apnsOnly(async ({ path }) => {
        seen.push(path);
        return path.endsWith('old-phone')
          ? { status: 410, body: JSON.stringify({ reason: 'Unregistered' }) }
          : { status: 200, body: '' };
      })
    );
    expect(seen.sort()).toEqual(['/3/device/old-phone', '/3/device/phone']);
    expect(result).toEqual({ sent: 1, skipped: 0, invalidated: 1 });
    expect(tokensLeft()).toEqual(['phone']);
  });

  it('clears the stored token when APNs says the device is unregistered', async () => {
    // Previously nothing could clear a dead token, because the sender always
    // reported success — so the same dead token was retried every week forever.
    fake = digestFake([{ user_id: 'u1', devices: [ios('dead-token')] }]);
    const { transport } = transportReturning([
      { status: 410, body: JSON.stringify({ reason: 'Unregistered' }) },
    ]);
    const generateDigests = await loadGenerateDigests();

    const result = await generateDigests(apnsOnly(transport, { sleep: async () => {} }));

    expect(result).toEqual({ sent: 0, skipped: 0, invalidated: 1 });
    expect(tokensLeft()).toEqual([]);
  });

  it('counts a transient failure as skipped and leaves the token in place', async () => {
    fake = digestFake([{ user_id: 'u1', devices: [ios('tok-1')] }]);
    const { transport } = transportReturning([{ status: 503, body: '' }]);
    const generateDigests = await loadGenerateDigests();

    const result = await generateDigests(
      apnsOnly(transport, { sleep: async () => {}, maxAttempts: 2 })
    );

    expect(result).toEqual({ sent: 0, skipped: 1, invalidated: 0 });
    expect(tokensLeft()).toEqual(['tok-1']);
  });

  it('does not report deliveries when APNs is not configured', async () => {
    fake = digestFake([{ user_id: 'u1', devices: [ios('tok-1')] }]);
    const generateDigests = await loadGenerateDigests();

    const result = await generateDigests({ apns: { config: null }, fcm: { config: null } });

    expect(result).toEqual({ sent: 0, skipped: 1, invalidated: 0 });
  });

  it('skips users with no token without contacting APNs', async () => {
    fake = digestFake([{ user_id: 'u1', devices: [] }]);
    const { transport, seen } = transportReturning([{ status: 200, body: '' }]);
    const generateDigests = await loadGenerateDigests();

    const result = await generateDigests(apnsOnly(transport));

    expect(result).toEqual({ sent: 0, skipped: 1, invalidated: 0 });
    expect(seen).toHaveLength(0);
  });

  it('pages through everyone who is due, with one clock for the run', async () => {
    const people = Array.from({ length: 1001 }, (_, i) => ({
      user_id: `u${String(i).padStart(4, '0')}`,
      devices: [ios(`tok-${i}`)],
    }));
    fake = digestFake(people);
    const { transport, seen } = transportReturning([{ status: 200, body: '' }]);
    const generateDigests = await loadGenerateDigests();

    await expect(generateDigests(apnsOnly(transport))).resolves.toMatchObject({ sent: 1001 });
    expect(new Set(seen.map((request) => request.path)).size).toBe(1001);
    expect(fake.rpcCalls.map((call) => call.args.p_after)).toEqual([null, 'u0499', 'u0999']);
    expect(new Set(fake.rpcCalls.map((call) => call.args.p_now)).size).toBe(1);
  });

  it('fails loudly when the query fails, rather than reporting nobody', async () => {
    fake = digestFake([]);
    const generateDigests = await loadGenerateDigests();
    fake.fail('rpc.weekly_digest_batch', { message: 'connection refused' });
    await expect(generateDigests({})).rejects.toThrow('connection refused');
  });

  it('sends to an Android-only user (previously excluded by the query)', async () => {
    // The digest query filtered on `.not('apns_token', 'is', null)`, so a user with
    // only an FCM token was never even considered.
    fake = digestFake([
      { user_id: 'u1', devices: [android('android-token')] },
    ]);
    const fcmSends: string[] = [];
    const generateDigests = await loadGenerateDigests();

    const result = await generateDigests({
      apns: { config: null },
      fcm: {
        config: {
          projectId: 'p',
          clientEmail: 'e@x.com',
          privateKey: rsaKey,
        },
        transport: async (request) => {
          if (request.url.includes('oauth2')) {
            return { status: 200, body: JSON.stringify({ access_token: 'ya29.fake' }) };
          }
          fcmSends.push(request.body);
          return { status: 200, body: '{}' };
        },
      },
    });

    expect(result).toEqual({ sent: 1, skipped: 0, invalidated: 0 });
    expect(fcmSends).toHaveLength(1);
    expect(JSON.parse(fcmSends[0]).message.token).toBe('android-token');
  });

  it('forgets every phone FCM reports as UNREGISTERED', async () => {
    fake = digestFake([
      { user_id: 'u1', devices: [android('dead-android'), android('dead-too')] },
    ]);
    const generateDigests = await loadGenerateDigests();

    const result = await generateDigests({
      apns: { config: null },
      fcm: {
        config: { projectId: 'p', clientEmail: 'e@x.com', privateKey: rsaKey },
        sleep: async () => {},
        transport: async (request) => {
          if (request.url.includes('oauth2')) {
            return { status: 200, body: JSON.stringify({ access_token: 'ya29.fake' }) };
          }
          return {
            status: 404,
            body: JSON.stringify({
              error: { status: 'NOT_FOUND', details: [{ errorCode: 'UNREGISTERED' }] },
            }),
          };
        },
      },
    });

    expect(result).toEqual({ sent: 0, skipped: 0, invalidated: 2 });
    expect(tokensLeft()).toEqual([]);
  });

  it('returns zeroed counts when there are no users at all', async () => {
    fake = digestFake([]);
    const generateDigests = await loadGenerateDigests();

    await expect(generateDigests(apnsOnly(async () => ({ status: 200, body: '' })))).resolves.toEqual({
      sent: 0,
      skipped: 0,
      invalidated: 0,
    });
  });
});
