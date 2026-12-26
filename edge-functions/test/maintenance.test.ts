import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { captureLog, loadApp } from './helpers/app.js';
import { createSupabaseFake } from './helpers/supabase-fake.js';

interface Expired extends Record<string, unknown> {
  id: string;
  user_id: string;
  audio_paths: string[];
}

let logs: string[];
beforeEach(() => {
  logs = captureLog();
});
afterEach(() => vi.restoreAllMocks());

/** The two SQL functions over a list, so repeated batches behave as in Postgres. */
async function setup(count: number) {
  let expired: Expired[] = Array.from({ length: count }, (_, i) => ({
    id: `l${i}`,
    user_id: 'u',
    audio_paths: i % 2 ? [] : [`u/l${i}.m4a`],
  }));
  const fake = createSupabaseFake({
    objects: ['u/kept.m4a', ...expired.flatMap((l) => l.audio_paths)],
    rpc: {
      expired_deleted_loci: (args) => expired.slice(0, args.p_limit as number),
      purge_deleted_loci: (args) => {
        const ids = args.p_ids as string[];
        const before = expired.length;
        expired = expired.filter((l) => !ids.includes(l.id));
        return before - expired.length;
      },
      cleanup_login_attempts: () => 4,
      cleanup_auth_audit_log: () => 9,
    },
  });
  await loadApp(fake);
  const jobs = await import('../src/jobs/maintenance.js');
  const { runScheduledJob } = await import('../src/lib/logger.js');
  return { fake, jobs, runScheduledJob, left: () => expired };
}

describe('purgeDeletedLoci', () => {
  it('removes recordings and rows across batches and logs the count', async () => {
    const { fake, jobs, runScheduledJob, left } = await setup(1100);

    await runScheduledJob('purge-deleted-loci', jobs.purgeDeletedLoci);

    expect(left()).toEqual([]);
    expect([...fake.objects]).toEqual(['u/kept.m4a']);
    expect(fake.rpcCalls[0].args).toEqual({ p_retention_days: 30, p_limit: 500 });
    const line = logs.map((l) => JSON.parse(l)).find((l) => l.msg === 'cron completed');
    expect(line).toMatchObject({ job: 'purge-deleted-loci', purged: 1100, failed: 0 });
  });

  it('keeps a row whose recording could not be removed', async () => {
    const { fake, jobs, left } = await setup(4);
    fake.fail('storage.remove', { message: 'disk unavailable' });

    await expect(jobs.purgeDeletedLoci()).resolves.toEqual({ purged: 2, failed: 2 });
    expect(left().map((l) => l.id)).toEqual(['l0', 'l2']);
  });

  it('stops when a full batch makes no progress', async () => {
    const { fake, jobs } = await setup(500);
    fake.client.rpc = vi.fn(async (name: string) =>
      name === 'expired_deleted_loci'
        ? { data: Array(500).fill({ id: 'x', user_id: 'u', audio_paths: [] }), error: null }
        : { data: 0, error: null }
    ) as never;
    await expect(jobs.purgeDeletedLoci()).resolves.toEqual({ purged: 0, failed: 0 });
  });

  it('reports a failed query as a failed run', async () => {
    const { fake, jobs } = await setup(1);
    fake.fail('rpc.expired_deleted_loci', { message: 'timeout' });
    await expect(jobs.purgeDeletedLoci()).rejects.toThrow('timeout');
  });
});

it('cleans up login attempts and returns the count', async () => {
  const { fake, jobs } = await setup(0);
  await expect(jobs.cleanupLoginAttempts()).resolves.toEqual({ recordsDeleted: 4 });
  expect(fake.rpcCalls[0].args).toEqual({ p_retention_days: 30 });
});

it('cleans up sign-in records after 30 days, and fails loudly', async () => {
  const { fake, jobs } = await setup(0);
  await expect(jobs.cleanupAuditLog()).resolves.toEqual({ recordsDeleted: 9 });
  expect(fake.rpcCalls[0]).toEqual({
    name: 'cleanup_auth_audit_log',
    args: { p_retention_days: 30 },
  });
  fake.fail('rpc.cleanup_auth_audit_log', { message: 'timeout' });
  await expect(jobs.cleanupAuditLog()).rejects.toThrow('timeout');
});
