import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { captureLog } from './helpers/app.js';
import { checkConfig } from '../src/lib/config.js';

let logs: string[];
beforeEach(() => {
  logs = captureLog();
  vi.stubEnv('SUPABASE_URL', 'http://supabase.test');
  vi.stubEnv('SUPABASE_SERVICE_KEY', 'service-key');
  vi.stubEnv('APPLE_CLIENT_ID', 'app.lociate.ios');
  vi.stubEnv('APPLE_SECRET', '');
  vi.stubEnv('REDIS_URL', '');
});
afterEach(() => {
  vi.unstubAllEnvs();
  vi.restoreAllMocks();
});

describe('checkConfig', () => {
  it('refuses to start in production without APPLE_SECRET', () => {
    vi.stubEnv('NODE_ENV', 'production');
    expect(() => checkConfig()).toThrow('Missing APPLE_SECRET');
  });

  it('starts in production with it, and says that rate limits are per process', () => {
    vi.stubEnv('NODE_ENV', 'production');
    vi.stubEnv('APPLE_SECRET', 'not-a-jwt');
    expect(() => checkConfig()).not.toThrow();
    expect(logs.join('\n')).toContain('APPLE_SECRET is not a JWT with an expiry');
    expect(logs.join('\n')).toContain('REDIS_URL is not set');
  });

  it('only notes the missing secret elsewhere', () => {
    vi.stubEnv('NODE_ENV', 'development');
    expect(() => checkConfig()).not.toThrow();
    expect(logs.join('\n')).toContain('Apple grant revocation');
    expect(logs.join('\n')).not.toContain('REDIS_URL is not set');
  });
});
