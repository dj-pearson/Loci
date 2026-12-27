import { Hono } from 'hono';
import { getSupabaseAdmin } from '../middleware/auth.js';
import { hasInternalToken } from '../middleware/internal-auth.js';
import { getRedisClient, rateLimitStore } from '../middleware/rate-limit.js';
import { log } from '../lib/logger.js';
import { appleSecretStatus } from '../lib/apple-revoke.js';

const health = new Hono();

const startTime = Date.now();
const VERSION = process.env.EDGE_FUNCTION_VERSION || '1.0.0';

/** A single dependency probe that hangs must not hang the whole health check. */
const PROBE_TIMEOUT_MS = 3000;

interface ServiceStatus {
  status: 'healthy' | 'unhealthy' | 'skipped';
  latencyMs?: number;
  error?: string;
  expiresAt?: string;
}

/**
 * US-215: the probes used `String(e)`, which renders a supabase-js error object as
 * the literal "[object Object]" — so the health payload and its log line told an
 * operator nothing about what had actually failed.
 */
function describeError(error: unknown): string {
  if (error instanceof Error) return error.message;
  if (error && typeof error === 'object') {
    const candidate = error as { message?: unknown; error?: unknown; code?: unknown };
    if (typeof candidate.message === 'string') {
      return candidate.code ? `${candidate.message} (${String(candidate.code)})` : candidate.message;
    }
    if (typeof candidate.error === 'string') return candidate.error;
    try {
      return JSON.stringify(error);
    } catch {
      return 'unserializable error';
    }
  }
  return String(error);
}

/**
 * US-215: without a timeout a wedged TCP connection makes /api/health hang until
 * the container healthcheck's own timeout fires, which reads as a total outage
 * rather than one degraded dependency.
 */
async function withTimeout<T>(probe: PromiseLike<T>, label: string): Promise<T> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  try {
    return await Promise.race([
      probe,
      new Promise<never>((_resolve, reject) => {
        timer = setTimeout(
          () => reject(new Error(`${label} probe timed out after ${PROBE_TIMEOUT_MS}ms`)),
          PROBE_TIMEOUT_MS
        );
      }),
    ]);
  } finally {
    if (timer) clearTimeout(timer);
  }
}

// GET /api/health/live: the process answers. Docker and Traefik use this one, so an
// outage elsewhere does not take the webhook route out of service.
health.get('/live', (c) => c.json({ status: 'ok' }));

// GET /api/health: readiness. Anyone may see up or down; which dependency failed and
// why is for holders of INTERNAL_JOB_TOKEN.
health.get('/', async (c) => {
  const supabase = getSupabaseAdmin();

  const [database, storage, auth, redis] = await Promise.all([
    checkDatabase(supabase),
    checkStorage(supabase),
    checkAuth(supabase),
    checkRedis(),
  ]);

  // Not a dependency that can go down, but account deletion stops revoking Apple
  // grants without it, and nothing a user sees would say so.
  const services = { database, storage, auth, redis, appleRevocation: appleSecretStatus() };

  // `skipped` is not a failure: a single-instance deployment with no Redis is a
  // valid configuration, and reporting it unhealthy would keep the container out
  // of the load balancer forever.
  const unhealthy = Object.entries(services)
    .filter(([, value]) => value.status === 'unhealthy')
    .map(([name]) => name);

  const status = unhealthy.length === 0 ? 'ok' : 'degraded';
  const detail = {
    status,
    version: VERSION,
    nodeVersion: process.version,
    uptime: Math.floor((Date.now() - startTime) / 1000),
    timestamp: new Date().toISOString(),
    services,
    // `memory` with Redis configured means each process counts on its own.
    rateLimits: rateLimitStore(),
  };

  if (unhealthy.length > 0) {
    log.error('health check degraded', {
      unhealthy,
      details: Object.fromEntries(
        unhealthy.map((name) => [name, services[name as keyof typeof services].error])
      ),
    });
  }

  return c.json(hasInternalToken(c) ? detail : { status }, unhealthy.length === 0 ? 200 : 503);
});

async function checkRedis(): Promise<ServiceStatus> {
  const client = getRedisClient();
  if (!client) {
    return {
      status: 'skipped',
      error: 'REDIS_URL not configured',
    };
  }

  const start = Date.now();
  try {
    const pong = await withTimeout(client.ping(), 'redis');
    if (pong !== 'PONG') throw new Error(`unexpected PING reply: ${pong}`);
    return { status: 'healthy', latencyMs: Date.now() - start };
  } catch (e) {
    return { status: 'unhealthy', latencyMs: Date.now() - start, error: describeError(e) };
  }
}

async function checkDatabase(supabase: ReturnType<typeof getSupabaseAdmin>): Promise<ServiceStatus> {
  const start = Date.now();
  try {
    const { error } = await withTimeout(
      Promise.resolve(supabase.rpc('health_check_ping')),
      'database'
    );
    if (error) throw error;
    return { status: 'healthy', latencyMs: Date.now() - start };
  } catch (e) {
    return { status: 'unhealthy', latencyMs: Date.now() - start, error: describeError(e) };
  }
}

async function checkStorage(supabase: ReturnType<typeof getSupabaseAdmin>): Promise<ServiceStatus> {
  const start = Date.now();
  try {
    const { data, error } = await withTimeout(supabase.storage.listBuckets(), 'storage');
    if (error) throw error;
    const hasAudioBucket = data?.some((b) => b.name === 'loci-audio');
    if (!hasAudioBucket) {
      return { status: 'unhealthy', latencyMs: Date.now() - start, error: 'loci-audio bucket not found' };
    }
    return { status: 'healthy', latencyMs: Date.now() - start };
  } catch (e) {
    return { status: 'unhealthy', latencyMs: Date.now() - start, error: describeError(e) };
  }
}

async function checkAuth(supabase: ReturnType<typeof getSupabaseAdmin>): Promise<ServiceStatus> {
  const start = Date.now();
  try {
    // Admin API: list users with limit 1 to verify auth service is responsive
    const { error } = await withTimeout(
      supabase.auth.admin.listUsers({ page: 1, perPage: 1 }),
      'auth'
    );
    if (error) throw error;
    return { status: 'healthy', latencyMs: Date.now() - start };
  } catch (e) {
    return { status: 'unhealthy', latencyMs: Date.now() - start, error: describeError(e) };
  }
}

export default health;
