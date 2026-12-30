import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { cpSync, mkdtempSync, readdirSync, readFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

const web = new URL('../', import.meta.url);
const read = (path: string) => readFileSync(new URL(path, web), 'utf8');
const vars = new Map(
  [...read('wrangler.toml').split(/^\[vars\]$/m)[1].matchAll(/^([A-Z0-9_]+) = "(.*)"$/gm)].map(
    ([, name, value]) => [name, value]
  )
);

/** Pages ignores dashboard variables while wrangler.toml exists, so a name missing here cannot be set. */
test('wrangler.toml has every variable the build reads', () => {
  const sources = [
    'astro.config.mjs',
    ...['scripts', 'src'].flatMap((directory) =>
      readdirSync(new URL(directory, web), { recursive: true, encoding: 'utf8' })
        .filter((file) => /\.(mjs|ts|astro)$/.test(file))
        .map((file) => `${directory}/${file}`)
    ),
  ];
  const names = sources.flatMap((file) =>
    [...read(file).matchAll(/(?:env\.|required\(\s*')([A-Z][A-Z0-9_]+)/g)].map((match) => match[1])
  );
  const setByOthers = new Set(['CF_PAGES', 'NODE_ENV']);
  const wanted = new Set(names.filter((name) => !setByOthers.has(name)));
  assert.ok(wanted.has('APPLE_TEAM_ID') && wanted.has('PUBLIC_APP_STORE_ID'));
  assert.deepEqual([...wanted].filter((name) => !vars.has(name)), []);
});

test('the build uses a Node version the packages accept', () => {
  assert.ok(Number(vars.get('NODE_VERSION')) >= 24, vars.get('NODE_VERSION'));
});

test('a Pages build without the required values says where to set them', () => {
  const script = fileURLToPath(new URL('scripts/generate-association-files.mjs', web));
  const result = spawnSync(process.execPath, [script], {
    env: { PATH: process.env.PATH, CF_PAGES: '1', APPLE_TEAM_ID: '' },
    encoding: 'utf8',
  });
  assert.equal(result.status, 1);
  assert.match(result.stderr, /APPLE_TEAM_ID is not set.*web\/wrangler\.toml/);
});

test('no operator doc sends these values to the dashboard', () => {
  for (const file of ['DEPLOYMENT.md', 'LAUNCH_CHECKLIST.md', 'LAUNCH_RUNBOOK.md', 'README.md']) {
    for (const paragraph of read(`../${file}`).split(/\n\s*\n|\n- \[ \]/)) {
      if (!/APPLE_TEAM_ID|ANDROID_SHA256_CERT_FP|PUBLIC_(APP|PLAY)_STORE/.test(paragraph)) continue;
      assert.doesNotMatch(paragraph, /Pages (dashboard|project settings)/, file);
    }
  }
});

test('the launch steps end with turning on the store links', () => {
  for (const file of ['DEPLOYMENT.md', 'LAUNCH_CHECKLIST.md', 'LAUNCH_RUNBOOK.md']) {
    const text = read(`../${file}`);
    assert.ok(text.includes('PUBLIC_APP_STORE_ID') && text.includes('PUBLIC_PLAY_STORE_URL'), file);
  }
});

/** Runs a copy of the script as a Pages build, so that it writes to a throwaway folder. */
function pagesBuild() {
  const folder = mkdtempSync(join(tmpdir(), 'lociate-association-'));
  const script = join(folder, 'scripts', 'generate.mjs');
  cpSync(new URL('scripts/generate-association-files.mjs', web), script);
  return {
    run: (fingerprints: string, playStoreUrl = '') =>
      spawnSync(process.execPath, [script], {
        env: {
          PATH: process.env.PATH,
          CF_PAGES: '1',
          APPLE_TEAM_ID: 'A1B2C3D4E5',
          ANDROID_SHA256_CERT_FP: fingerprints,
          PUBLIC_PLAY_STORE_URL: playStoreUrl,
        },
        encoding: 'utf8',
      }),
    links: () => JSON.parse(readFileSync(join(folder, 'public', '.well-known', 'assetlinks.json'), 'utf8')),
  };
}

test('the site can go live before the Android app, but not after it, without the signing keys', () => {
  const { run, links } = pagesBuild();
  const before = run('');
  assert.equal(before.status, 0, before.stderr);
  assert.match(before.stderr, /ANDROID_SHA256_CERT_FP is not set/);
  assert.deepEqual(links(), [], 'no placeholder is published');

  const after = run('', 'https://play.google.com/store/apps/details?id=app.lociate.android');
  assert.equal(after.status, 1);
  assert.match(after.stderr, /ANDROID_SHA256_CERT_FP is not set.*web\/wrangler\.toml/);
});

test('every signing key that Play lists ends up in assetlinks.json', () => {
  const { run, links: read } = pagesBuild();
  const keys = ['0a', '1B', '2c'].map((pair) => Array(32).fill(pair).join(':'));
  assert.equal(run(keys.join(', ')).status, 0);
  const links = read();
  assert.deepEqual(links[0].target.sha256_cert_fingerprints, keys.map((key) => key.toUpperCase()));
  assert.equal(run(`${keys[0]},${keys[1].slice(3)}`).status, 1, 'a cut-off key stops the build');
});
