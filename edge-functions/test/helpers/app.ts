import { vi } from 'vitest';
import type { SupabaseFake } from './supabase-fake.js';

/** The real app, middleware included, over a fake Supabase and fresh rate limits. */
export async function loadApp(fake: SupabaseFake) {
  vi.resetModules();
  vi.doMock('@supabase/supabase-js', () => ({ createClient: () => fake.client }));
  process.env.SUPABASE_URL = 'http://supabase.test';
  process.env.SUPABASE_SERVICE_KEY = 'service-key';
  delete process.env.REDIS_URL;
  const { createApp } = await import('../../src/app.js');
  const app = createApp();

  const post = (path: string, body?: unknown, headers: Record<string, string> = {}) =>
    app.request(path, {
      method: 'POST',
      headers: { 'content-type': 'application/json', ...headers },
      body: body === undefined || typeof body === 'string' ? body : JSON.stringify(body),
    });
  return { app, post };
}

/** Collects structured log lines and keeps them out of the test output. */
export function captureLog(): string[] {
  const lines: string[] = [];
  vi.spyOn(console, 'log').mockImplementation((line) => void lines.push(String(line)));
  vi.spyOn(console, 'error').mockImplementation((line) => void lines.push(String(line)));
  return lines;
}
