import { generateKeyPairSync } from 'node:crypto';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { resetApnsTokenCache, type ApnsConfig, type ApnsRequest } from '../src/lib/apns.js';
import { resetFcmTokenCache, type FcmConfig, type FcmRequest } from '../src/lib/fcm.js';
import { dispatchPush, type PushDevice } from '../src/lib/push.js';

let apnsConfig: ApnsConfig;
let fcmConfig: FcmConfig;

beforeEach(() => {
  const ec = generateKeyPairSync('ec', {
    namedCurve: 'prime256v1',
    privateKeyEncoding: { type: 'pkcs8', format: 'pem' },
    publicKeyEncoding: { type: 'spki', format: 'pem' },
  }) as unknown as { privateKey: string };
  const rsa = generateKeyPairSync('rsa', {
    modulusLength: 2048,
    privateKeyEncoding: { type: 'pkcs8', format: 'pem' },
    publicKeyEncoding: { type: 'spki', format: 'pem' },
  }) as unknown as { privateKey: string };

  apnsConfig = {
    keyP8: ec.privateKey,
    keyId: 'KEYID12345',
    teamId: 'TEAMID1234',
    topic: 'app.lociate.ios',
    host: 'https://api.sandbox.push.apple.com',
  };
  fcmConfig = {
    projectId: 'lociate-test',
    clientEmail: 'fcm@lociate-test.iam.gserviceaccount.com',
    privateKey: rsa.privateKey,
  };
});

afterEach(() => {
  resetApnsTokenCache();
  resetFcmTokenCache();
  vi.restoreAllMocks();
});

function apnsTransport(status: number, body = '') {
  const seen: ApnsRequest[] = [];
  return {
    seen,
    transport: async (request: ApnsRequest) => {
      seen.push(request);
      return { status, body };
    },
  };
}

function fcmTransport(status: number, body = '{}') {
  const seen: FcmRequest[] = [];
  return {
    seen,
    sends: () => seen.filter((r) => r.url.includes('messages:send')),
    transport: async (request: FcmRequest) => {
      seen.push(request);
      if (request.url.includes('oauth2')) {
        return { status: 200, body: JSON.stringify({ access_token: 'ya29.fake' }) };
      }
      return { status, body };
    },
  };
}

const ios = (token: string): PushDevice => ({ platform: 'ios', token });
const android = (token: string): PushDevice => ({ platform: 'android', token });
const platforms = (devices: PushDevice[]) => devices.map((device) => device.platform).sort();

const message = { title: 'Digest', body: '2 loci this week' };
const noSleep = async () => {};

describe('dispatchPush', () => {
  it('sends nothing to someone without a phone', async () => {
    const result = await dispatchPush({ userId: 'u1', devices: [] }, message);

    expect(result).toEqual({ delivered: [], invalid: [], failed: [] });
  });

  it('sends to iOS only when only an APNs token exists', async () => {
    const apns = apnsTransport(200);
    const fcm = fcmTransport(200);

    const result = await dispatchPush(
      { userId: 'u1', devices: [ios('ios-token')] },
      message,
      { apns: { config: apnsConfig, transport: apns.transport }, fcm: { config: fcmConfig, transport: fcm.transport } }
    );

    expect(platforms(result.delivered)).toEqual(['ios']);
    expect(apns.seen).toHaveLength(1);
    expect(fcm.sends()).toHaveLength(0);
  });

  it('sends to Android only when only an FCM token exists', async () => {
    // The regression this guards: the digest query filtered on apns_token, so an
    // Android-only user could never receive anything.
    const apns = apnsTransport(200);
    const fcm = fcmTransport(200);

    const result = await dispatchPush(
      { userId: 'u1', devices: [android('android-token')] },
      message,
      { apns: { config: apnsConfig, transport: apns.transport }, fcm: { config: fcmConfig, transport: fcm.transport } }
    );

    expect(platforms(result.delivered)).toEqual(['android']);
    expect(fcm.sends()).toHaveLength(1);
    expect(apns.seen).toHaveLength(0);
  });

  it('sends to both platforms for a user with two devices', async () => {
    const apns = apnsTransport(200);
    const fcm = fcmTransport(200);

    const result = await dispatchPush(
      { userId: 'u1', devices: [ios('ios-token'), android('android-token')] },
      message,
      { apns: { config: apnsConfig, transport: apns.transport }, fcm: { config: fcmConfig, transport: fcm.transport } }
    );

    expect(platforms(result.delivered)).toEqual(['android', 'ios']);
    expect(apns.seen).toHaveLength(1);
    expect(fcm.sends()).toHaveLength(1);
  });

  it('sends to two phones on the same platform and says which one is gone', async () => {
    const seen: string[] = [];
    const result = await dispatchPush(
      { userId: 'u1', devices: [ios('phone'), ios('old-phone')] },
      message,
      {
        apns: {
          config: apnsConfig,
          transport: async ({ path }) => {
            seen.push(path);
            return path.endsWith('/phone')
              ? { status: 200, body: '' }
              : { status: 410, body: JSON.stringify({ reason: 'Unregistered' }) };
          },
        },
      }
    );
    expect(seen).toHaveLength(2);
    expect(result).toEqual({ delivered: [ios('phone')], invalid: [ios('old-phone')], failed: [] });
  });

  it('passes the locus id in each platform\'s expected key casing', async () => {
    const apns = apnsTransport(200);
    const fcm = fcmTransport(200);

    await dispatchPush(
      { userId: 'u1', devices: [ios('ios'), android('android')] },
      { ...message, locusId: 'locus-42' },
      { apns: { config: apnsConfig, transport: apns.transport }, fcm: { config: fcmConfig, transport: fcm.transport } }
    );

    // iOS reads `locusId`; the Android messaging service reads `locus_id`.
    expect(JSON.parse(apns.seen[0].body).locusId).toBe('locus-42');
    expect(JSON.parse(fcm.sends()[0].body).message.data.locus_id).toBe('locus-42');
  });

  it('marks only the dead platform invalid when the other succeeds', async () => {
    const apns = apnsTransport(410, JSON.stringify({ reason: 'Unregistered' }));
    const fcm = fcmTransport(200);

    const result = await dispatchPush(
      { userId: 'u1', devices: [ios('dead-ios'), android('live-android')] },
      message,
      {
        apns: { config: apnsConfig, transport: apns.transport, sleep: noSleep },
        fcm: { config: fcmConfig, transport: fcm.transport },
      }
    );

    expect(platforms(result.invalid)).toEqual(['ios']);
    expect(platforms(result.delivered)).toEqual(['android']);
    expect(result.failed).toEqual([]);
  });

  it('separates a transient failure from a dead token', async () => {
    vi.spyOn(console, 'error').mockImplementation(() => {});
    const apns = apnsTransport(503);
    const fcm = fcmTransport(200);

    const result = await dispatchPush(
      { userId: 'u1', devices: [ios('ios'), android('android')] },
      message,
      {
        apns: { config: apnsConfig, transport: apns.transport, sleep: noSleep, maxAttempts: 1 },
        fcm: { config: fcmConfig, transport: fcm.transport },
      }
    );

    // A 503 must not cause the token to be wiped from the database.
    expect(platforms(result.failed)).toEqual(['ios']);
    expect(result.invalid).toEqual([]);
    expect(platforms(result.delivered)).toEqual(['android']);
  });

  it('treats an unconfigured platform as failed rather than invalid', async () => {
    vi.spyOn(console, 'warn').mockImplementation(() => {});

    const result = await dispatchPush(
      { userId: 'u1', devices: [ios('ios'), android('android')] },
      message,
      { apns: { config: null }, fcm: { config: null } }
    );

    expect(platforms(result.failed)).toEqual(['android', 'ios']);
    // Critically: missing credentials must never wipe a user's tokens.
    expect(result.invalid).toEqual([]);
  });

  it('does not let one platform failing prevent the other from sending', async () => {
    vi.spyOn(console, 'error').mockImplementation(() => {});
    const fcm = fcmTransport(200);

    const result = await dispatchPush(
      { userId: 'u1', devices: [ios('ios'), android('android')] },
      message,
      {
        apns: {
          config: apnsConfig,
          transport: async () => {
            throw new Error('ECONNRESET');
          },
          sleep: noSleep,
          maxAttempts: 1,
        },
        fcm: { config: fcmConfig, transport: fcm.transport },
      }
    );

    expect(platforms(result.delivered)).toEqual(['android']);
    expect(platforms(result.failed)).toEqual(['ios']);
  });
});
