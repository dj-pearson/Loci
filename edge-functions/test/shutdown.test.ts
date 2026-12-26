import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { createServer } from 'node:http';
import type { AddressInfo } from 'node:net';
import { expect, it } from 'vitest';
import { REPO } from './helpers/files.js';

async function freePort(): Promise<number> {
  const probe = createServer().listen(0);
  await once(probe, 'listening');
  const { port } = probe.address() as AddressInfo;
  probe.close();
  return port;
}

it('finishes the request in flight after SIGTERM, then exits 0', async () => {
  // A database that takes a while, so the webhook is still open when the signal lands.
  let reached!: () => void;
  const databaseReached = new Promise<void>((resolve) => (reached = resolve));
  const database = createServer((request, response) => {
    reached();
    setTimeout(() => {
      response.writeHead(200, { 'content-type': 'application/json' });
      response.end(request.url?.includes('/rpc/') ? '{"status":"applied"}' : '[]');
    }, 700);
  }).listen(0);
  await once(database, 'listening');

  const port = await freePort();
  const child = spawn(process.execPath, ['--import', 'tsx', 'src/index.ts'], {
    cwd: `${REPO}/edge-functions`,
    env: {
      PATH: process.env.PATH,
      PORT: String(port),
      SUPABASE_URL: `http://127.0.0.1:${(database.address() as AddressInfo).port}`,
      SUPABASE_SERVICE_KEY: 'service-key',
      REVENUECAT_WEBHOOK_SECRET: 'secret',
    },
  });
  let output = '';
  child.stdout.on('data', (chunk) => (output += chunk));
  child.stderr.on('data', (chunk) => (output += chunk));
  const exited = once(child, 'exit');

  try {
    await expect.poll(() => output, { timeout: 15_000 }).toContain('"msg":"started"');
    const pending = fetch(`http://127.0.0.1:${port}/api/webhook/revenuecat`, {
      method: 'POST',
      headers: { authorization: 'secret' },
      body: JSON.stringify({
        event: {
          id: 'e1',
          type: 'RENEWAL',
          app_user_id: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
          entitlement_ids: ['premium'],
          event_timestamp_ms: Date.now(),
        },
      }),
    });
    await databaseReached;
    child.kill('SIGTERM');

    const response = await pending;
    expect(response.status).toBe(200);
    await expect(response.json()).resolves.toEqual({ status: 'applied' });

    const [code, signal] = await exited;
    expect({ code, signal }, output).toEqual({ code: 0, signal: null });
    expect(output).toContain('"msg":"stopped"');
  } finally {
    child.kill('SIGKILL');
    database.close();
  }
}, 30_000);
