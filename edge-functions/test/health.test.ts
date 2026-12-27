import { afterEach, describe, expect, it, vi } from 'vitest';

interface HealthFakeOptions {
  databaseError?: string;
  storageBuckets?: Array<{ name: string }> | null;
  storageError?: string;
  authError?: string;
  /** null = Redis not configured / already failed over. */
  redis?: { pingReply?: string; pingError?: string } | null;
}

interface HealthBody {
  status: string;
  rateLimits?: string;
  services: Record<string, { status: string; error?: string; latencyMs?: number; expiresAt?: string }>;
}

function healthFake(options: HealthFakeOptions = {}) {
  return {
    rpc: async () => ({
      data: null,
      error: options.databaseError ? { message: options.databaseError } : null,
    }),
    from: () => ({
      select: () => ({
        limit: async () => ({
          data: [],
          error: options.databaseError ? { message: options.databaseError } : null,
        }),
      }),
    }),
    storage: {
      listBuckets: async () => ({
        data: options.storageBuckets ?? [{ name: 'loci-audio' }],
        error: options.storageError ? { message: options.storageError } : null,
      }),
    },
    auth: {
      admin: {
        listUsers: async () => ({
          data: { users: [] },
          error: options.authError ? { message: options.authError } : null,
        }),
      },
    },
  };
}

let fake: ReturnType<typeof healthFake>;
let redisOptions: HealthFakeOptions['redis'] = { pingReply: 'PONG' };

vi.mock('../src/middleware/auth.js', () => ({
  getSupabaseAdmin: () => fake,
  authMiddleware: async (_c: unknown, next: () => Promise<void>) => next(),
}));

// US-215: the Redis probe reads the shared client through rate-limit's accessor.
// Stubbing it here keeps the health tests off a real Redis instance.
vi.mock('../src/middleware/rate-limit.js', () => ({
  rateLimitStore: () => (redisOptions && !redisOptions.pingError ? 'redis' : 'memory'),
  getRedisClient: () =>
    redisOptions === null
      ? null
      : {
          ping: async () => {
            if (redisOptions?.pingError) throw new Error(redisOptions.pingError);
            return redisOptions?.pingReply ?? 'PONG';
          },
        },
}));

const TOKEN = 'health-token';

/** Reads as an operator by default, since only they see which dependency failed. */
async function get(options: HealthFakeOptions = {}, path = '/', authorization = `Bearer ${TOKEN}`) {
  process.env.INTERNAL_JOB_TOKEN = TOKEN;
  fake = healthFake(options);
  redisOptions = 'redis' in options ? options.redis : { pingReply: 'PONG' };
  vi.resetModules();
  const route = (await import('../src/routes/health.js')).default;
  return route.request(path, { headers: { authorization } });
}

afterEach(() => {
  delete process.env.INTERNAL_JOB_TOKEN;
  delete process.env.APPLE_CLIENT_ID;
  delete process.env.APPLE_SECRET;
  vi.unstubAllEnvs();
  vi.resetModules();
  vi.restoreAllMocks();
});

describe('GET /api/health', () => {
  it('reports ok with per-dependency status when everything is healthy', async () => {
    const response = await get();

    expect(response.status).toBe(200);
    const body = (await response.json()) as HealthBody;
    expect(body).toMatchObject({ status: 'ok' });
    expect(body.services.database.status).toBe('healthy');
    expect(body.services.storage.status).toBe('healthy');
    expect(body.services.auth.status).toBe('healthy');
    expect(body.services.redis.status).toBe('healthy');
  });

  it('returns 503 degraded when the database check fails', async () => {
    const response = await get({ databaseError: 'connection refused' });

    expect(response.status).toBe(503);
    const body = (await response.json()) as HealthBody;
    expect(body.status).toBe('degraded');
    expect(body.services.database.status).toBe('unhealthy');
  });

  it('returns 503 when the audio bucket is missing', async () => {
    // A deployment where 005_storage_bucket.sql never ran looks healthy to a
    // naive check but cannot store a single recording.
    const response = await get({ storageBuckets: [{ name: 'something-else' }] });

    expect(response.status).toBe(503);
    const body = (await response.json()) as HealthBody;
    expect(body.services.storage.error).toContain('loci-audio');
  });

  it('returns 503 when the auth service is unreachable', async () => {
    const response = await get({ authError: 'gotrue unavailable' });

    expect(response.status).toBe(503);
    const body = (await response.json()) as HealthBody;
    expect(body.services.auth.status).toBe('unhealthy');
  });

  it('reports redis unhealthy when PING fails', async () => {
    // Redis backs auth rate-limit persistence, so losing it silently degrades
    // brute-force protection to per-instance in-memory counters.
    const response = await get({ redis: { pingError: 'ECONNREFUSED' } });

    expect(response.status).toBe(503);
    const body = (await response.json()) as HealthBody;
    expect(body.services.redis.status).toBe('unhealthy');
    expect(body.services.redis.error).toContain('ECONNREFUSED');
  });

  it('reports redis unhealthy on an unexpected PING reply', async () => {
    const response = await get({ redis: { pingReply: 'WAT' } });

    expect(response.status).toBe(503);
    const body = (await response.json()) as HealthBody;
    expect(body.services.redis.status).toBe('unhealthy');
  });

  it('treats an unconfigured redis as skipped, not unhealthy', async () => {
    // A single-instance deployment with no Redis is a valid configuration.
    // Reporting it unhealthy would keep the container out of the load balancer
    // forever.
    const response = await get({ redis: null });

    expect(response.status).toBe(200);
    const body = (await response.json()) as HealthBody;
    expect(body.status).toBe('ok');
    expect(body.services.redis.status).toBe('skipped');
  });

  it('names every unhealthy dependency rather than only the first', async () => {
    const response = await get({
      databaseError: 'connection refused',
      authError: 'gotrue down',
    });

    const body = (await response.json()) as HealthBody;
    expect(body.services.database.status).toBe('unhealthy');
    expect(body.services.auth.status).toBe('unhealthy');
    expect(body.services.storage.status).toBe('healthy');
  });

  it('surfaces the real error message, not "[object Object]"', async () => {
    // supabase-js returns error objects, and String() on one yields
    // "[object Object]" — which told an operator nothing.
    const response = await get({ databaseError: 'connection refused' });

    const body = (await response.json()) as HealthBody;
    expect(body.services.database.error).toContain('connection refused');
    expect(body.services.database.error).not.toContain('[object Object]');
  });

  it('reports a latency figure for each probed dependency', async () => {
    const body = (await (await get()).json()) as HealthBody;

    for (const name of ['database', 'storage', 'auth', 'redis']) {
      expect(typeof body.services[name].latencyMs).toBe('number');
    }
  });

  it('does not leak connection strings or secrets in the payload', async () => {
    const serialized = await (await get()).text();

    expect(serialized).not.toMatch(/postgres:\/\//);
    expect(serialized).not.toMatch(/service_role/i);
    expect(serialized).not.toMatch(/SUPABASE_/);
  });

  it('tells the public only whether it is up', async () => {
    const response = await get({ databaseError: 'connection refused' }, '/', 'Bearer guess');

    expect(response.status).toBe(503);
    await expect(response.json()).resolves.toEqual({ status: 'degraded' });
  });
});

describe('Apple grant revocation', () => {
  const jwt = (exp: number) =>
    ['{"alg":"ES256"}', JSON.stringify({ iss: 'TEAM', exp })]
      .map((part) => Buffer.from(part).toString('base64url'))
      .join('.') + '.sig';
  const withSecret = (secret: string) => {
    process.env.APPLE_CLIENT_ID = 'app.lociate.ios';
    process.env.APPLE_SECRET = secret;
  };
  const days = (n: number) => Math.floor(Date.now() / 1000) + n * 86_400;

  it('is skipped outside production when unset', async () => {
    const body = (await (await get()).json()) as HealthBody;
    expect(body.services.appleRevocation.status).toBe('skipped');
  });

  it('is unhealthy in production when unset', async () => {
    vi.stubEnv('NODE_ENV', 'production');
    const response = await get();
    expect(response.status).toBe(503);
    const body = (await response.json()) as HealthBody;
    expect(body.services.appleRevocation).toMatchObject({
      status: 'unhealthy',
      error: expect.stringContaining('APPLE_SECRET'),
    });
  });

  it('shows when the secret expires', async () => {
    withSecret(jwt(days(90)));
    const response = await get();
    expect(response.status).toBe(200);
    const body = (await response.json()) as HealthBody;
    expect(body.services.appleRevocation).toEqual({
      status: 'healthy',
      expiresAt: new Date(days(90) * 1000).toISOString(),
    });
  });

  it('warns in the last month and fails once expired', async () => {
    withSecret(jwt(days(10)));
    let body = (await (await get()).json()) as HealthBody;
    expect(body.services.appleRevocation).toMatchObject({ status: 'healthy', error: expect.stringContaining('rotate') });

    withSecret(jwt(days(-1)));
    const response = await get();
    expect(response.status).toBe(503);
    body = (await response.json()) as HealthBody;
    expect(body.services.appleRevocation.error).toContain('expired');
  });

  it('fails on a value that is not a JWT', async () => {
    withSecret('not-a-jwt');
    const body = (await (await get()).json()) as HealthBody;
    expect(body.services.appleRevocation.status).toBe('unhealthy');
  });

  it('never prints the secret', async () => {
    const secret = jwt(days(90));
    withSecret(secret);
    expect(await (await get()).text()).not.toContain(secret.split('.')[1]);
  });
});

describe('rate limit store', () => {
  it('says where counts are kept', async () => {
    expect(((await (await get()).json()) as HealthBody).rateLimits).toBe('redis');
    const body = (await (await get({ redis: { pingError: 'down' } })).json()) as HealthBody;
    expect(body.rateLimits).toBe('memory');
  });
});

describe('GET /api/health/live', () => {
  it('is 200 with every dependency down', async () => {
    const response = await get(
      { databaseError: 'down', storageError: 'down', authError: 'down', redis: { pingError: 'down' } },
      '/live'
    );

    expect(response.status).toBe(200);
    await expect(response.json()).resolves.toEqual({ status: 'ok' });
  });
});
