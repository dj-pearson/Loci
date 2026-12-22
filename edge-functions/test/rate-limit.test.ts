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

async function hit(app: Hono, ip = '203.0.113.7') {
  return app.request('/x', { headers: { 'x-forwarded-for': ip } });
}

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

    await app.request('/x', { headers: { 'x-forwarded-for': '198.51.100.9, 10.0.0.1' } });
    const second = await app.request('/x', {
      headers: { 'x-forwarded-for': '198.51.100.9, 10.0.0.2' },
    });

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
      (await app.request('/x', { headers: { 'x-user': user, 'x-forwarded-for': '1.1.1.1' } })).status;

    expect(await as('ann')).toBe(200);
    expect(await as('ben')).toBe(200);
    expect(await as('ann')).toBe(429);
  });

  it('configures the documented limits for each endpoint class', async () => {
    const limiters = await loadLimiters();
    const cases: Array<[keyof typeof limiters, string]> = [
      ['rateLimitDefault', '60'],
      ['rateLimitInvite', '5'],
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
