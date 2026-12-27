import { BlockList, isIP } from 'node:net';
import type { IncomingMessage } from 'node:http';
import { createMiddleware } from 'hono/factory';
import type { Context } from 'hono';
import Redis from 'ioredis';
import { apiError } from '../lib/http.js';
import { log } from '../lib/logger.js';
import { captureError } from '../lib/crash-reporting.js';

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

  peek(key: string): RateLimitEntry | null {
    const existing = this.store.get(key);
    return existing && Date.now() < existing.resetAt ? existing : null;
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

// MARK: - Falling back to memory

/**
 * With REDIS_URL set, every replica is meant to share one budget. While Redis is away
 * each process counts on its own, so a limit is worth as many times its value as there
 * are replicas. That has to be seen: an error line once a minute while it lasts, and
 * one report to Sentry per outage.
 */
const FALLBACK_LOG_INTERVAL_MS = 60_000;
const fallback = { since: 0, requests: 0, loggedAt: 0 };

function noteFallback(reason: string): void {
  const now = Date.now();
  fallback.requests++;
  if (!fallback.since) {
    fallback.since = now;
    captureError(new Error(`rate limits fell back to per-process memory: ${reason}`), {
      kind: 'rate-limit-fallback',
    });
  }
  if (now - fallback.loggedAt >= FALLBACK_LOG_INTERVAL_MS) {
    fallback.loggedAt = now;
    log.error('rate limits are counted per process until redis is back', {
      reason,
      since: new Date(fallback.since).toISOString(),
      requests: fallback.requests,
    });
  }
}

function noteShared(): void {
  if (!fallback.since) return;
  log.info('rate limits are shared again', {
    afterMs: Date.now() - fallback.since,
    requests: fallback.requests,
  });
  fallback.since = 0;
  fallback.requests = 0;
  fallback.loggedAt = 0;
}

/** Where counts are kept right now, for the health check. */
export function rateLimitStore(): 'redis' | 'memory' {
  return getRedisClient()?.status === 'ready' ? 'redis' : 'memory';
}

async function increment(key: string, windowMs: number): Promise<RateLimitEntry> {
  const client = getRedisClient();
  if (!client) return memoryStore.increment(key, windowMs);
  if (client.status === 'ready') {
    try {
      const entry = await incrementInRedis(client, key, windowMs);
      noteShared();
      return entry;
    } catch (error) {
      noteFallback(error instanceof Error ? error.message : String(error));
      return memoryStore.increment(key, windowMs);
    }
  }
  noteFallback(`redis is ${client.status}`);
  return memoryStore.increment(key, windowMs);
}

/** The count so far, without adding to it. */
async function peek(key: string): Promise<number> {
  const client = getRedisClient();
  if (client?.status === 'ready') {
    try {
      return Number((await client.get(key)) ?? 0);
    } catch (error) {
      noteFallback(error instanceof Error ? error.message : String(error));
    }
  } else if (client) {
    noteFallback(`redis is ${client.status}`);
  }
  return memoryStore.peek(key)?.count ?? 0;
}

// MARK: - Keys

/**
 * Peers whose X-Forwarded-For is believed: the Docker networks Kong and Traefik reach
 * the sidecar on, and loopback. Anyone else could write the header themselves.
 */
const TRUSTED_PROXIES = new BlockList();
TRUSTED_PROXIES.addSubnet('127.0.0.0', 8, 'ipv4');
TRUSTED_PROXIES.addSubnet('10.0.0.0', 8, 'ipv4');
TRUSTED_PROXIES.addSubnet('172.16.0.0', 12, 'ipv4');
TRUSTED_PROXIES.addSubnet('192.168.0.0', 16, 'ipv4');
TRUSTED_PROXIES.addAddress('::1', 'ipv6');
TRUSTED_PROXIES.addSubnet('fc00::', 7, 'ipv6');

function normalizeAddress(address: string): string {
  const trimmed = address.trim();
  return trimmed.toLowerCase().startsWith('::ffff:') && isIP(trimmed.slice(7)) === 4
    ? trimmed.slice(7)
    : trimmed;
}

function isTrustedProxy(address: string): boolean {
  const family = isIP(address);
  return family !== 0 && TRUSTED_PROXIES.check(address, family === 4 ? 'ipv4' : 'ipv6');
}

/** The socket's remote address, from @hono/node-server. Absent outside it. */
function peerAddress(c: Context): string | null {
  const incoming = (c.env as { incoming?: IncomingMessage } | undefined)?.incoming;
  const address = incoming?.socket?.remoteAddress;
  return address ? normalizeAddress(address) : null;
}

/**
 * The client's address. X-Forwarded-For counts only when the request came from a
 * trusted proxy, and then its last entry that is not one: every proxy appends what it
 * saw, and only what a trusted proxy appended is known to be true.
 */
export function clientIp(c: Context): string {
  const peer = peerAddress(c);
  if (!peer) return 'unknown';
  if (!isTrustedProxy(peer)) return peer;
  const hops = (c.req.header('x-forwarded-for') ?? '')
    .split(',')
    .map(normalizeAddress)
    .filter(Boolean);
  for (let i = hops.length - 1; i >= 0; i--) {
    if (!isTrustedProxy(hops[i])) return hops[i];
  }
  return hops[0] ?? peer;
}

function ipKey(c: Context): string {
  return `ip:${clientIp(c)}`;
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

/** Invite routes by IP, before authentication: accounts are free to make. */
export const rateLimitInviteIp = createRateLimiter({
  max: 20,
  windowMs: 60_000,
  keyExtractor: ipKey,
  endpoint: 'invite-ip',
});

/**
 * Wrong invite codes. A code is 6 characters from 32, about 30 bits, so the per-user and
 * per-IP request limits only slow down someone with many accounts and addresses; this
 * counts misses across everyone. At 100 an hour, with 1,000 live codes, a year of
 * guessing finds about one (100 * 24 * 365 * 1000 / 32^6 = 0.8).
 *
 * The cost: while the budget is spent, nobody can join a household. One address may
 * spend at most a tenth of it, so locking everyone out takes ten.
 */
export const INVITE_MISS_LIMITS = { global: 100, perIp: 10, windowMs: 60 * 60 * 1000 };
const INVITE_MISS_RETRY_AFTER_S = 300;

export const inviteMissLimit = createMiddleware(async (c, next) => {
  const keys = {
    global: 'ratelimit:invite-miss:global',
    perIp: `ratelimit:invite-miss:${ipKey(c)}`,
  };
  const [global, perIp] = await Promise.all([peek(keys.global), peek(keys.perIp)]);
  if (global >= INVITE_MISS_LIMITS.global || perIp >= INVITE_MISS_LIMITS.perIp) {
    if (global >= INVITE_MISS_LIMITS.global) {
      log.warn('invite codes locked for everyone: too many wrong codes', {
        limit: INVITE_MISS_LIMITS.global,
      });
    }
    c.header('Retry-After', String(INVITE_MISS_RETRY_AFTER_S));
    return apiError(c, 429, 'rate_limited', 'Too many wrong invite codes. Try again later.', {
      retryAfter: INVITE_MISS_RETRY_AFTER_S,
    });
  }
  await next();
  if (c.res.status === 404) {
    const body = (await c.res.clone().json().catch(() => null)) as { error?: string } | null;
    if (body?.error === 'invalid_code') {
      await Promise.all([
        increment(keys.global, INVITE_MISS_LIMITS.windowMs),
        increment(keys.perIp, INVITE_MISS_LIMITS.windowMs),
      ]);
    }
  }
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
