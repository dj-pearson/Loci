import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

import { LEGAL, missingLegalFacts } from '../src/legal.ts';

const script = fileURLToPath(new URL('../scripts/check-legal.mjs', import.meta.url));
const run = (env: Record<string, string>) =>
  spawnSync(process.execPath, [script], { env: { PATH: process.env.PATH ?? '', ...env }, encoding: 'utf8' });

test('an empty fact is reported by name', () => {
  const filled = Object.fromEntries(Object.keys(LEGAL).map((name) => [name, 'x']));
  assert.deepEqual(missingLegalFacts(filled), []);
  assert.deepEqual(missingLegalFacts({ ...filled, serverCountry: ' ' }), ['serverCountry']);
});

test('a production build stops while a fact is empty, and a local build only warns', (t) => {
  const missing = missingLegalFacts();
  if (missing.length === 0) {
    t.skip('every fact is set');
    return;
  }
  const production: Record<string, string>[] = [{ CF_PAGES: '1' }, { NODE_ENV: 'production' }];
  for (const env of production) {
    const result = run(env);
    assert.equal(result.status, 1, JSON.stringify(env));
    assert.match(result.stderr, new RegExp(`Not set in web/src/legal.ts: .*${missing[0]}`));
  }
  const local = run({});
  assert.equal(local.status, 0, local.stderr);
  assert.match(local.stderr, /a production build stops/);
});
