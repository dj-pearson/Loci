import { createMiddleware } from 'hono/factory';
import type { Context } from 'hono';
import Redis from 'ioredis';
import { apiError } from '../lib/http.js';
import { log } from '../lib/logger.js';

interface RateLimitEntry {
  count: number;
  resetAt: number;
}

interface RateLimitOptions {
  /** Maximum requests allowed in the window. */
  max: number;
  windowMs: number;
  /** Defaults to the signed-in user, then the IP. */
  keyExtractor?: (c: Context) => string;
  /** Namespaces the counter, so limits do not share a budget. */
  endpoint?: string;
}

// MARK: - Stores

class InMemoryStore {
  private store = new Map<string, RateLimitEntry>();

  constructor() {
    // unref: housekeeping must not keep a stopping process alive.
    setInterval(() => {
      const now = Date.now();
      for (const [key, entry] of this.store) {
        if (now >= entry.resetAt) this.store.delete(key);
      }
    }, 5 * 60 * 1000).unref();
  }

  increment(key: string, windowMs: number): RateLimitEntry {
    const now = Date.now();
    const existing = this.store.get(key);
    if (existing && now < existing.resetAt) {
      existing.count++;
      return existing;
    }
    const entry = { count: 1, resetAt: now + windowMs };
    this.store.set(key, entry);
    return entry;
  }
}

const memoryStore = new InMemoryStore();

async function incrementInRedis(
  client: Redis,
  key: string,
  windowMs: number
): Promise<RateLimitEntry> {
  const count = await client.incr(key);
  let ttl = await client.ttl(key);
  if (ttl < 0) {
    // New key, or one left without an expiry by a crash between these calls.
    ttl = Math.ceil(windowMs / 1000);
    await client.expire(key, ttl);
  }
  return { count, resetAt: Date.now() + ttl * 1000 };
}

// MARK: - Redis connection

const MAX_RECONNECT_DELAY_MS = 30_000;

let redis: Redis | null = null;
let redisAvailable = false;

function noteRedisState(available: boolean, reason?: string): void {
  if (available === redisAvailable) return;
  redisAvailable = available;
  if (available) log.info('rate limiting uses redis');
  else log.warn('redis is unavailable, rate limiting falls back to memory', { reason });
}

/**
 * The shared client, or null when REDIS_URL is unset. ioredis reconnects by itself
 * for as long as the process lives; requests use memory while it is away. The
 * offline queue stays off so a request never waits for a reconnect.
 */
export function getRedisClient(): Redis | null {
  const url = process.env.REDIS_URL;
  if (!url) return null;
  if (!redis) {
    redis = new Redis(url, {
      maxRetriesPerRequest: 1,
      enableOfflineQueue: false,
      retryStrategy: (attempt) => Math.min(attempt * 200, MAX_RECONNECT_DELAY_MS),
    });
    redis.on('ready', () => noteRedisState(true));
    redis.on('close', () => noteRedisState(false, 'connection closed'));
    // Without a listener ioredis prints to the console itself.
    redis.on('error', (error: Error) => noteRedisState(false, error.message));
  }
  return redis;
}

/** Closes the connection on shutdown. */
export async function closeRedis(): Promise<void> {
  const client = redis;
  redis = null;
  if (!client) return;
  try {
    await client.quit();
  } catch {
    client.disconnect();
  }
}

async function increment(key: string, windowMs: number): Promise<RateLimitEntry> {
  const client = getRedisClient();
  if (client?.status === 'ready') {
    try {
      return await incrementInRedis(client, key, windowMs);
    } catch (error) {
      log.warn('redis command failed, counting in memory', {
        error: error instanceof Error ? error.message : String(error),
      });
    }
  }
  return memoryStore.increment(key, windowMs);
}

// MARK: - Keys

/** Traefik replaces X-Forwarded-For at the edge, so its first entry is the client. */
function ipKey(c: Context): string {
  const ip =
    c.req.header('x-forwarded-for')?.split(',')[0]?.trim() ||
    c.req.header('x-real-ip') ||
    'unknown';
  return `ip:${ip}`;
}

function userKey(c: Context): string {
  const user = c.get('user') as { id: string } | undefined;
  return user ? `user:${user.id}` : ipKey(c);
}

// MARK: - Middleware

export function createRateLimiter(options: RateLimitOptions) {
  const { max, windowMs, keyExtractor = userKey, endpoint = 'default' } = options;

  return createMiddleware(async (c, next) => {
    const entry = await increment(`ratelimit:${endpoint}:${keyExtractor(c)}`, windowMs);
    const retryAfter = Math.max(1, Math.ceil((entry.resetAt - Date.now()) / 1000));

    c.header('X-RateLimit-Limit', String(max));
    c.header('X-RateLimit-Remaining', String(Math.max(0, max - entry.count)));
    c.header('X-RateLimit-Reset', String(Math.ceil(entry.resetAt / 1000)));

    if (entry.count > max) {
      c.header('Retry-After', String(retryAfter));
      return apiError(c, 429, 'rate_limited', `Too many requests. Try again in ${retryAfter} s.`, {
        retryAfter,
      });
    }

    await next();
  });
}

/** Every /api request, before authentication. Loose, because a household shares one IP. */
export const rateLimitIp = createRateLimiter({
  max: 300,
  windowMs: 60_000,
  keyExtractor: ipKey,
  endpoint: 'ip',
});

/** Signed-in requests. Mount after the auth middleware, or it counts by IP. */
export const rateLimitDefault = createRateLimiter({ max: 60, windowMs: 60_000 });

/** Invite routes, so codes cannot be guessed. Mount after the auth middleware. */
export const rateLimitInvite = createRateLimiter({
  max: 5,
  windowMs: 60_000,
  endpoint: 'invite',
});

export const rateLimitWebhook = createRateLimiter({
  max: 100,
  windowMs: 60_000,
  keyExtractor: ipKey,
  endpoint: 'webhook',
});

export const rateLimitHealth = createRateLimiter({
  max: 10,
  windowMs: 60_000,
  keyExtractor: ipKey,
  endpoint: 'health',
});
