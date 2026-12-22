import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { captureLog, loadApp } from './helpers/app.js';
import { createSupabaseFake } from './helpers/supabase-fake.js';

/** Routes a stranger may call. Adding one here is a decision, not a formality. */
const PUBLIC = ['GET /api/health', 'GET /api/health/live'];

const digest = vi.fn(() => [] as unknown[]);
const setup = () => loadApp(createSupabaseFake({ rpc: { weekly_digest_batch: digest } }));

beforeEach(() => {
  captureLog();
  digest.mockClear();
  process.env.INTERNAL_JOB_TOKEN = 'job-token';
  process.env.REVENUECAT_WEBHOOK_SECRET = 'webhook-secret';
});
afterEach(() => {
  delete process.env.INTERNAL_JOB_TOKEN;
  delete process.env.REVENUECAT_WEBHOOK_SECRET;
  vi.restoreAllMocks();
});

describe('every route', () => {
  it('rejects an anonymous caller unless it is on the public list', async () => {
    const { app } = await setup();
    const routes = [
      ...new Set(app.routes.filter((r) => r.method !== 'ALL').map((r) => `${r.method} ${r.path}`)),
    ];
    expect(routes).toEqual(expect.arrayContaining(PUBLIC));
    expect(routes.length).toBeGreaterThan(PUBLIC.length + 5);

    for (const route of routes.filter((r) => !PUBLIC.includes(r))) {
      const [method, path] = route.split(' ');
      for (const headers of [{}, { authorization: 'Bearer anon-key' }, { apikey: 'anon-key' }]) {
        const response = await app.request(path, {
          method,
          headers: headers as Record<string, string>,
          body: method === 'GET' ? undefined : '{}',
        });
        expect(response.status, route).toBe(401);
        await expect(response.json()).resolves.toMatchObject({ error: 'unauthorized' });
      }
    }
    expect(digest).not.toHaveBeenCalled();
  });

  it('leaves no trace of the retired ones', async () => {
    const { post } = await setup();
    for (const path of [
      '/api/loci/analyze/run',
      '/api/loci/contextual-select',
      '/api/household/invite/regenerate',
      '/api/auth/verify-limits',
    ]) {
      expect([401, 404], path).toContain((await post(path, {})).status);
    }
  });

  it('answers an unknown path in the contract shape', async () => {
    const { post } = await setup();
    const response = await post('/api/nope', {});
    expect(response.status).toBe(404);
    await expect(response.json()).resolves.toMatchObject({ error: 'not_found' });
  });
});

describe('POST /api/digest/run', () => {
  const token = { authorization: 'Bearer job-token' };

  it('runs with the token, on schedule unless told otherwise', async () => {
    const { post } = await setup();
    const response = await post('/api/digest/run', undefined, token);
    expect(response.status).toBe(200);
    await expect(response.json()).resolves.toEqual({ sent: 0, skipped: 0, invalidated: 0 });
    await post('/api/digest/run', { ignoreSchedule: true }, token);
    expect(digest.mock.calls.map((call) => (call as unknown[])[0])).toMatchObject([
      { p_ignore_schedule: false },
      { p_ignore_schedule: true },
    ]);
  });

  it('does not exist while the token is unset', async () => {
    delete process.env.INTERNAL_JOB_TOKEN;
    const { post } = await setup();
    for (const authorization of ['Bearer job-token', 'Bearer undefined', 'Bearer ']) {
      expect((await post('/api/digest/run', undefined, { authorization })).status).toBe(404);
    }
    expect(digest).not.toHaveBeenCalled();
  });
});
