import { Hono } from 'hono';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

/** A Redis that can be taken away and given back, as ioredis reports it. */
const redis = vi.hoisted(() => ({
  status: 'connecting',
  counts: new Map<string, number>(),
  listeners: new Map<string, (error?: Error) => void>(),
  options: undefined as undefined | { retryStrategy: (n: number) => number | null; enableOfflineQueue: boolean },
  created: 0,
  broken: false,
}));

vi.mock('ioredis', () => ({
  default: class {
    constructor(_url: string, options: NonNullable<typeof redis.options>) {
      redis.options = options;
      redis.created++;
    }
    get status() {
      return redis.status;
    }
    on(event: string, listener: () => void) {
      redis.listeners.set(event, listener);
    }
    async incr(key: string) {
      if (redis.broken || redis.status !== 'ready') throw new Error('redis unavailable');
      redis.counts.set(key, (redis.counts.get(key) ?? 0) + 1);
      return redis.counts.get(key);
    }
    async get(key: string) {
      if (redis.broken || redis.status !== 'ready') throw new Error('redis unavailable');
      return redis.counts.has(key) ? String(redis.counts.get(key)) : null;
    }
    async expire() {}
    async ttl() {
      return -1;
    }
  },
}));

async function loadLimiters() {
  vi.resetModules();
  return import('../src/middleware/rate-limit.js');
}

function appWith(middleware: Parameters<Hono['use']>[1]) {
  const app = new Hono();
  app.use('/x', middleware);
  app.get('/x', (c) => c.json({ ok: true }));
  return app;
}

/** What @hono/node-server passes: the socket, whose address is the peer. */
const peer = (remoteAddress: string) => ({ incoming: { socket: { remoteAddress } } });
/** Kong on the Docker network. */
const KONG = peer('172.18.0.4');

async function hit(app: Hono, ip = '203.0.113.7') {
  return app.request('/x', { headers: { 'x-forwarded-for': ip } }, KONG);
}

const logged = (pattern: string) =>
  vi.mocked(console.error).mock.calls.concat(vi.mocked(console.log).mock.calls)
    .map(([line]) => String(line))
    .filter((line) => line.includes(pattern));

beforeEach(() => {
  delete process.env.REDIS_URL;
  redis.status = 'connecting';
  redis.counts.clear();
  redis.created = 0;
  redis.broken = false;
  vi.spyOn(console, 'log').mockImplementation(() => {});
  vi.spyOn(console, 'error').mockImplementation(() => {});
});

afterEach(() => {
  vi.restoreAllMocks();
});

describe('rate limiting', () => {
  it('allows requests up to the limit and sets the standard headers', async () => {
    const { createRateLimiter } = await loadLimiters();
    const app = appWith(createRateLimiter({ max: 3, windowMs: 60_000, endpoint: 'test-allow' }));

    const first = await hit(app);
    expect(first.status).toBe(200);
    expect(first.headers.get('X-RateLimit-Limit')).toBe('3');
    expect(first.headers.get('X-RateLimit-Remaining')).toBe('2');
    expect(first.headers.get('X-RateLimit-Reset')).toBeTruthy();

    expect((await hit(app)).status).toBe(200);
    expect((await hit(app)).headers.get('X-RateLimit-Remaining')).toBe('0');
  });

  it('returns 429 with Retry-After once the limit is exceeded', async () => {
    const { createRateLimiter } = await loadLimiters();
    const app = appWith(createRateLimiter({ max: 2, windowMs: 60_000, endpoint: 'test-429' }));

    await hit(app);
    await hit(app);
    const blocked = await hit(app);

    expect(blocked.status).toBe(429);
    expect(Number(blocked.headers.get('Retry-After'))).toBeGreaterThan(0);
    await expect(blocked.json()).resolves.toMatchObject({
      error: 'rate_limited',
      retryAfter: expect.any(Number),
    });
  });

  it('counts per IP, so one client cannot exhaust another', async () => {
    const { createRateLimiter } = await loadLimiters();
    const app = appWith(createRateLimiter({ max: 1, windowMs: 60_000, endpoint: 'test-per-ip' }));

    expect((await hit(app, '198.51.100.1')).status).toBe(200);
    expect((await hit(app, '198.51.100.1')).status).toBe(429);
    // A different client starts with a clean budget.
    expect((await hit(app, '198.51.100.2')).status).toBe(200);
  });

  it('takes the first entry of a multi-hop x-forwarded-for header', async () => {
    const { createRateLimiter } = await loadLimiters();
    const app = appWith(createRateLimiter({ max: 1, windowMs: 60_000, endpoint: 'test-xff' }));

    await app.request('/x', { headers: { 'x-forwarded-for': '198.51.100.9, 10.0.0.1' } }, KONG);
    const second = await app.request(
      '/x',
      { headers: { 'x-forwarded-for': '198.51.100.9, 10.0.0.2' } },
      KONG
    );

    // Same real client despite a different proxy hop.
    expect(second.status).toBe(429);
  });

  it('resets the budget after the window elapses', async () => {
    const { createRateLimiter } = await loadLimiters();
    const app = appWith(createRateLimiter({ max: 1, windowMs: 20, endpoint: 'test-window' }));

    expect((await hit(app)).status).toBe(200);
    expect((await hit(app)).status).toBe(429);

    await new Promise((resolve) => setTimeout(resolve, 30));
    expect((await hit(app)).status).toBe(200);
  });

  it('counts in memory when a connected Redis rejects the command', async () => {
    process.env.REDIS_URL = 'redis://localhost:6379';
    redis.status = 'ready';
    redis.broken = true;
    const { createRateLimiter } = await loadLimiters();
    const app = appWith(createRateLimiter({ max: 1, windowMs: 60_000, endpoint: 'test-broken' }));

    expect((await hit(app)).status).toBe(200);
    expect((await hit(app)).status).toBe(429);
  });

  it('degrades to in-memory counting when Redis is not connected', async () => {
    // REDIS_URL is set, but the server is not there. Requests must
    // still be counted rather than erroring or passing through unlimited.
    process.env.REDIS_URL = 'redis://localhost:6379';
    const { createRateLimiter } = await loadLimiters();
    const app = appWith(createRateLimiter({ max: 1, windowMs: 60_000, endpoint: 'test-fallback' }));

    expect((await hit(app)).status).toBe(200);
    expect((await hit(app)).status).toBe(429);
  });

  it('goes back to Redis once Redis is back', async () => {
    process.env.REDIS_URL = 'redis://localhost:6379';
    const { createRateLimiter } = await loadLimiters();
    const app = appWith(createRateLimiter({ max: 9, windowMs: 60_000, endpoint: 'test-return' }));
    const key = 'ratelimit:test-return:ip:203.0.113.7';
    const counted = () => redis.counts.get(key) ?? 0;

    redis.status = 'ready';
    redis.listeners.get('ready')?.();
    await hit(app);
    expect(counted()).toBe(1);

    redis.status = 'reconnecting';
    redis.listeners.get('error')?.(new Error('ECONNRESET'));
    expect((await hit(app)).status).toBe(200);
    expect(counted()).toBe(1);

    redis.status = 'ready';
    redis.listeners.get('ready')?.();
    await hit(app);
    expect(counted()).toBe(2);
    expect(redis.created).toBe(1);
  });

  it('never stops trying to reconnect, and never queues requests meanwhile', async () => {
    process.env.REDIS_URL = 'redis://localhost:6379';
    const { getRedisClient } = await loadLimiters();
    getRedisClient();
    expect(redis.options?.retryStrategy(1)).toBe(200);
    expect(redis.options?.retryStrategy(10_000)).toBe(30_000);
    expect(redis.options?.enableOfflineQueue).toBe(false);
  });

  it('counts per user once someone is signed in', async () => {
    const { createRateLimiter } = await loadLimiters();
    const app = new Hono<{ Variables: { user: { id: string } } }>();
    app.use('/x', async (c, next) => {
      c.set('user', { id: c.req.header('x-user') ?? '' });
      await next();
    });
    app.use('/x', createRateLimiter({ max: 1, windowMs: 60_000, endpoint: 'test-user' }));
    app.get('/x', (c) => c.json({ ok: true }));
    // Two people behind one household router.
    const as = async (user: string) =>
      (await app.request('/x', { headers: { 'x-user': user, 'x-forwarded-for': '1.1.1.1' } }, KONG))
        .status;

    expect(await as('ann')).toBe(200);
    expect(await as('ben')).toBe(200);
    expect(await as('ann')).toBe(429);
  });

  it('configures the documented limits for each endpoint class', async () => {
    const limiters = await loadLimiters();
    const cases: Array<[keyof typeof limiters, string]> = [
      ['rateLimitDefault', '60'],
      ['rateLimitInvite', '5'],
      ['rateLimitInviteIp', '20'],
      ['rateLimitWebhook', '100'],
      ['rateLimitHealth', '10'],
      ['rateLimitIp', '300'],
    ];

    for (const [name, expected] of cases) {
      const app = appWith(limiters[name] as Parameters<Hono['use']>[1]);
      const response = await hit(app, `192.0.2.${cases.findIndex(([n]) => n === name) + 1}`);
      expect(response.headers.get('X-RateLimit-Limit'), name as string).toBe(expected);
    }
  });
});

describe('client address', () => {
  const limited = async () => {
    const { createRateLimiter } = await loadLimiters();
    return appWith(createRateLimiter({ max: 1, windowMs: 60_000, endpoint: 'test-address' }));
  };

  it('ignores X-Forwarded-For from a peer that is not a proxy', async () => {
    const app = await limited();
    const direct = (forged: string) =>
      app.request('/x', { headers: { 'x-forwarded-for': forged } }, peer('203.0.113.50'));
    expect((await direct('198.51.100.1')).status).toBe(200);
    // A new forged address each time is still the same caller.
    expect((await direct('198.51.100.2')).status).toBe(429);
  });

  it('takes the last address a trusted proxy saw, not what the client wrote', async () => {
    const app = await limited();
    const viaKong = (header: string) =>
      app.request('/x', { headers: { 'x-forwarded-for': header } }, KONG);
    // Traefik appended the client, Kong appended Traefik.
    expect((await viaKong('198.51.100.9, 172.18.0.3')).status).toBe(200);
    expect((await viaKong('1.2.3.4, 198.51.100.9, 172.18.0.3')).status).toBe(429);
    expect((await viaKong('5.6.7.8, 198.51.100.10, 172.18.0.3')).status).toBe(200);
  });

  it('reads IPv4 peers in their IPv6 form', async () => {
    const app = await limited();
    const mapped = () =>
      app.request('/x', { headers: { 'x-forwarded-for': '198.51.100.11' } }, peer('::ffff:172.18.0.4'));
    expect((await mapped()).status).toBe(200);
    expect((await mapped()).status).toBe(429);
    expect((await hit(app, '198.51.100.12')).status).toBe(200);
  });

  it('puts requests without a socket in one bucket', async () => {
    const { clientIp } = await loadLimiters();
    const app = new Hono();
    app.get('/x', (c) => c.text(clientIp(c)));
    const response = await app.request('/x', { headers: { 'x-forwarded-for': '198.51.100.1' } });
    expect(await response.text()).toBe('unknown');
  });
});

describe('fallback to memory', () => {
  it('says so once a minute while Redis is away, and when it is back', async () => {
    process.env.REDIS_URL = 'redis://localhost:6379';
    const limiters = await loadLimiters();
    const app = appWith(limiters.createRateLimiter({ max: 50, windowMs: 60_000, endpoint: 'test-alert' }));

    for (let i = 0; i < 5; i++) await hit(app);
    expect(logged('rate limits are counted per process')).toHaveLength(1);
    expect(logged('rate limits are counted per process')[0]).toContain('redis is connecting');
    expect(limiters.rateLimitStore()).toBe('memory');

    redis.status = 'ready';
    await hit(app);
    expect(logged('rate limits are shared again')).toHaveLength(1);
    expect(limiters.rateLimitStore()).toBe('redis');
  });

  it('is quiet when no Redis was configured', async () => {
    const { createRateLimiter } = await loadLimiters();
    const app = appWith(createRateLimiter({ max: 5, windowMs: 60_000, endpoint: 'test-quiet' }));
    await hit(app);
    expect(logged('rate limits are counted per process')).toEqual([]);
  });
});

describe('wrong invite codes', () => {
  async function inviteApp() {
    const { inviteMissLimit, INVITE_MISS_LIMITS } = await loadLimiters();
    const app = new Hono();
    app.use('/x', inviteMissLimit);
    app.post('/x', async (c) => {
      const { code } = await c.req.json<{ code: string }>();
      return code === 'GOOD22'
        ? c.json({ valid: true })
        : c.json({ error: code === 'GONE22' ? 'expired' : 'invalid_code' }, code === 'GONE22' ? 410 : 404);
    });
    const guess = (ip: string, code: string) =>
      app.request(
        '/x',
        { method: 'POST', headers: { 'x-forwarded-for': ip }, body: JSON.stringify({ code }) },
        KONG
      );
    return { guess, limits: INVITE_MISS_LIMITS };
  }

  it('stops one address after its share of misses, and only that address', async () => {
    const { guess, limits } = await inviteApp();
    for (let i = 0; i < limits.perIp; i++) expect((await guess('198.51.100.1', 'BAD222')).status).toBe(404);
    const blocked = await guess('198.51.100.1', 'GOOD22');
    expect(blocked.status).toBe(429);
    expect(Number(blocked.headers.get('Retry-After'))).toBeGreaterThan(0);
    expect((await guess('198.51.100.2', 'GOOD22')).status).toBe(200);
  });

  it('stops everyone once the global budget is spent', async () => {
    const { guess, limits } = await inviteApp();
    for (let i = 0; i < limits.global; i++) {
      const ip = `198.51.${Math.floor(i / limits.perIp)}.1`;
      expect((await guess(ip, 'BAD222')).status).toBe(404);
    }
    expect((await guess('203.0.113.99', 'GOOD22')).status).toBe(429);
  });

  it('does not count right codes or other refusals', async () => {
    const { guess, limits } = await inviteApp();
    for (let i = 0; i < limits.perIp * 2; i++) {
      expect((await guess('198.51.100.3', i % 2 ? 'GOOD22' : 'GONE22')).status).not.toBe(429);
    }
  });
});
