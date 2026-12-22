import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import type { ApnsRequest, ApnsResponse } from '../src/lib/apns.js';
import type { DispatchOptions } from '../src/lib/push.js';
import { captureLog, loadApp } from './helpers/app.js';
import { createSupabaseFake, type SupabaseFake } from './helpers/supabase-fake.js';

interface DigestRow {
  user_id: string;
  apns_token: string | null;
  fcm_token: string | null;
  weekly_count: number;
  total_count: number;
  top_location: string | null;
}

let fake: SupabaseFake;

/**
 * Who is due, and their counts, is SQL: weekly_digest_batch, tested in
 * backend/tests/60_server_jobs_test.sql. Here it serves the rows in id order.
 */
function digestFake(people: Array<Partial<DigestRow> & { user_id: string }>) {
  const rows = people.map((person) => ({
    apns_token: null,
    fcm_token: null,
    weekly_count: 2,
    total_count: 7,
    top_location: 'Main Street',
    ...person,
  }));
  return createSupabaseFake({
    tables: { users: rows.map((row) => ({ id: row.user_id, ...row })) },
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
    fake = digestFake([{ user_id: 'u1', apns_token: 'tok-1' }]);
    const { transport, seen } = transportReturning([{ status: 200, body: '' }]);
    const generateDigests = await loadGenerateDigests();

    const result = await generateDigests(apnsOnly(transport));

    expect(result).toEqual({ sent: 1, skipped: 0, invalidated: 0 });
    expect(seen).toHaveLength(1);
    expect(seen[0].path).toBe('/3/device/tok-1');
    // The body should carry the computed weekly/total figures.
    const body = JSON.parse(seen[0].body);
    expect(body.aps.alert.body).toContain('2 loci this week');
    expect(body.aps.alert.body).toContain('Total: 7 loci');
    expect(body.aps.alert.body).toContain('Most visited: Main Street');
  });

  it('clears the stored token when APNs says the device is unregistered', async () => {
    // Previously nothing could clear a dead token, because the sender always
    // reported success — so the same dead token was retried every week forever.
    fake = digestFake([{ user_id: 'u1', apns_token: 'dead-token' }]);
    const { transport } = transportReturning([
      { status: 410, body: JSON.stringify({ reason: 'Unregistered' }) },
    ]);
    const generateDigests = await loadGenerateDigests();

    const result = await generateDigests(apnsOnly(transport, { sleep: async () => {} }));

    expect(result).toEqual({ sent: 0, skipped: 0, invalidated: 1 });
    expect(fake.tables.users[0].apns_token).toBeNull();
  });

  it('counts a transient failure as skipped and leaves the token in place', async () => {
    fake = digestFake([{ user_id: 'u1', apns_token: 'tok-1' }]);
    const { transport } = transportReturning([{ status: 503, body: '' }]);
    const generateDigests = await loadGenerateDigests();

    const result = await generateDigests(
      apnsOnly(transport, { sleep: async () => {}, maxAttempts: 2 })
    );

    expect(result).toEqual({ sent: 0, skipped: 1, invalidated: 0 });
    expect(fake.tables.users[0].apns_token).toBe('tok-1');
  });

  it('does not report deliveries when APNs is not configured', async () => {
    fake = digestFake([{ user_id: 'u1', apns_token: 'tok-1' }]);
    const generateDigests = await loadGenerateDigests();

    const result = await generateDigests({ apns: { config: null }, fcm: { config: null } });

    expect(result).toEqual({ sent: 0, skipped: 1, invalidated: 0 });
  });

  it('skips users with no token without contacting APNs', async () => {
    fake = digestFake([{ user_id: 'u1', apns_token: null }]);
    const { transport, seen } = transportReturning([{ status: 200, body: '' }]);
    const generateDigests = await loadGenerateDigests();

    const result = await generateDigests(apnsOnly(transport));

    expect(result).toEqual({ sent: 0, skipped: 1, invalidated: 0 });
    expect(seen).toHaveLength(0);
  });

  it('pages through everyone who is due, with one clock for the run', async () => {
    const people = Array.from({ length: 1001 }, (_, i) => ({
      user_id: `u${String(i).padStart(4, '0')}`,
      apns_token: `tok-${i}`,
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
      { user_id: 'u1', apns_token: null, fcm_token: 'android-token' },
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

  it('clears fcm_token, not apns_token, when FCM reports UNREGISTERED', async () => {
    fake = digestFake([
      { user_id: 'u1', apns_token: null, fcm_token: 'dead-android' },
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

    expect(result).toEqual({ sent: 0, skipped: 0, invalidated: 1 });
    expect(fake.tables.users[0].fcm_token).toBeNull();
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
