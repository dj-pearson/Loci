import { serve } from '@hono/node-server';
import cron from 'node-cron';
import { createApp } from './app.js';
import { cleanupAuditLog, cleanupLoginAttempts, purgeDeletedLoci } from './jobs/maintenance.js';
import { closeRedis, getRedisClient } from './middleware/rate-limit.js';
import { generateDigests } from './routes/push-digest.js';
import { checkConfig } from './lib/config.js';
import { captureError, flushCrashReporting, initCrashReporting } from './lib/crash-reporting.js';
import { errorFields, log, runningJobsSettled, runScheduledJob } from './lib/logger.js';

/** Under the 30 s stop_grace_period in the compose files. */
const SHUTDOWN_TIMEOUT_MS = 25_000;

process.on('unhandledRejection', (reason) => {
  log.error('unhandled rejection', errorFields(reason));
  captureError(reason, { kind: 'unhandledRejection' });
});
process.on('uncaughtException', (error) => {
  log.error('uncaught exception', errorFields(error));
  captureError(error, { kind: 'uncaughtException' });
  // The process is in an unknown state; let the orchestrator replace it.
  void flushCrashReporting(2000).finally(() => process.exit(1));
});

initCrashReporting();
checkConfig();
getRedisClient();

const schedule = (expression: string, name: string, job: () => Promise<unknown>) =>
  cron.schedule(
    expression,
    () => runScheduledJob(name, job, { onError: (error) => captureError(error, { job: name }) }),
    { timezone: 'UTC', noOverlap: true }
  );

const tasks = [
  // Hourly: each run sends to the time zones where it is Sunday 10:00.
  schedule('0 * * * *', 'push-digest', () => generateDigests()),
  schedule('10 3 * * *', 'cleanup-login-attempts', cleanupLoginAttempts),
  schedule('15 3 * * *', 'cleanup-audit-log', cleanupAuditLog),
  schedule('20 3 * * *', 'purge-deleted-loci', purgeDeletedLoci),
];

const port = parseInt(process.env.PORT || '3000', 10);
const server = serve({ fetch: createApp().fetch, port }, () => {
  log.info('started', {
    port,
    nodeVersion: process.version,
    version: process.env.EDGE_FUNCTION_VERSION || '1.0.0',
  });
});

let stopping = false;

/** Lets requests and jobs in progress finish, then exits 0. */
async function shutdown(signal: string): Promise<void> {
  if (stopping) return;
  stopping = true;
  log.info('stopping', { signal });

  setTimeout(() => {
    log.error('shutdown timed out, exiting with work unfinished');
    process.exit(1);
  }, SHUTDOWN_TIMEOUT_MS).unref();

  await Promise.all(tasks.map((task) => task.stop()));
  // close() waits for busy connections. One that turns idle afterwards would hold it
  // open until its keep-alive timeout, so keep dropping those.
  const dropIdle = setInterval(() => {
    if ('closeIdleConnections' in server) server.closeIdleConnections();
  }, 100);
  await new Promise<void>((resolve) => server.close(() => resolve()));
  clearInterval(dropIdle);
  await runningJobsSettled();
  await closeRedis();
  await flushCrashReporting(2000);
  log.info('stopped');
  process.exit(0);
}

process.on('SIGTERM', () => void shutdown('SIGTERM'));
process.on('SIGINT', () => void shutdown('SIGINT'));
