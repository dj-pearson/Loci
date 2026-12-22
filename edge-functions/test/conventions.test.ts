import { describe, expect, it } from 'vitest';
import { read, sources } from './helpers/files.js';

const src = sources('edge-functions/src', '.ts');

describe('logging', () => {
  it('goes through the redacting logger', () => {
    const offenders = src.filter(
      ({ path, text }) => !path.endsWith('lib/logger.ts') && /\bconsole\./.test(text)
    );
    expect(offenders.map((file) => file.path)).toEqual([]);
  });

  it('never writes an address', () => {
    const offenders = src.filter(({ text }) => /log\.\w+\([^;]*\b(ip|ipAddress|email)\b\s*[:,}]/.test(text));
    expect(offenders.map((file) => file.path)).toEqual([]);
  });
});

describe('environment', () => {
  // process.env.X, the `env` parameter of the push config readers, and names listed
  // as strings for checkConfig.
  const used = new Set(
    src.flatMap(({ text }) => [
      ...[...text.matchAll(/\benv\.([A-Z][A-Z0-9_]+)/g)].map((match) => match[1]),
      ...[...text.matchAll(/'((?:SUPABASE|APNS|FCM|APPLE|REVENUECAT|SENTRY|REDIS)_[A-Z0-9_]+)'/g)].map(
        (match) => match[1]
      ),
    ])
  );

  /** The keys of the edge-functions environment block. */
  function composeKeys(file: string): string[] {
    const service = /\n {2}edge-functions:\n([\s\S]*?)(?=\n {0,2}\S)/.exec(read(file))?.[1] ?? '';
    const block = /\n {4}environment:\n((?: {6}.*\n)+)/.exec(service)?.[1] ?? '';
    return [...block.matchAll(/^ {6}([A-Z][A-Z0-9_]*):/gm)].map((match) => match[1]);
  }

  it.each(['backend/docker-compose.yml', 'backend/docker-compose.prod.yml'])(
    '%s passes exactly what the code reads',
    (file) => {
      const passed = composeKeys(file);
      expect(used.size).toBeGreaterThan(10);
      expect([...used].filter((name) => !passed.includes(name) && name !== 'NODE_ENV')).toEqual([]);
      expect(passed.filter((name) => !used.has(name))).toEqual([]);
    }
  );

  it('documents each variable in both examples', () => {
    const names = (file: string) => [...read(file).matchAll(/^([A-Z][A-Z0-9_]*)=/gm)].map((m) => m[1]);
    const edge = names('edge-functions/.env.example');
    expect([...used].filter((name) => !edge.includes(name) && name !== 'NODE_ENV')).toEqual([]);

    // Set by the compose file itself, or named differently there.
    const internal = ['SUPABASE_URL', 'SUPABASE_SERVICE_KEY', 'REDIS_URL', 'PORT', 'NODE_ENV'];
    const backend = names('backend/.env.example');
    expect([...used].filter((name) => !backend.includes(name) && !internal.includes(name))).toEqual([]);
  });
});

describe('container', () => {
  const dockerfile = read('edge-functions/Dockerfile');

  it('runs as a non-root user on a pinned image', () => {
    const final = dockerfile.slice(dockerfile.lastIndexOf('\nFROM '));
    expect(final).toMatch(/^USER node$/m);
    expect(dockerfile).toMatch(/^FROM node:24-alpine@sha256:[0-9a-f]{64} AS base$/m);
  });

  it('is judged by liveness', () => {
    expect(read('edge-functions/healthcheck.mjs')).toContain("path: '/api/health/live'");
  });

  it('exposes only the webhook and health routes on its own domain', () => {
    expect(read('backend/docker-compose.prod.yml')).toContain(
      '&& (Path(`/api/webhook/revenuecat`) || PathPrefix(`/api/health`))"'
    );
  });
});
