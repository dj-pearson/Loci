import assert from 'node:assert/strict';
import { test } from 'node:test';
import { appUrlForPath, isMobile } from '../src/lib/open-link.ts';

const id = '3f2504e0-4f89-41d3-9a0c-0305e82c3301';

test('a valid note id becomes lociate://locus/<id>', () => {
  for (const path of [`/open/${id}`, `/open/${id}/`, `/locus/${id}`]) {
    assert.equal(appUrlForPath(path), `lociate://locus/${id}`);
  }
  assert.equal(
    appUrlForPath(`/open/${id.toUpperCase()}`),
    `lociate://locus/${id}`
  );
});

test('a missing or malformed id gives no app URL', () => {
  for (const path of [
    '/open',
    '/open/',
    '/open/not-a-uuid',
    `/open/${id}0`,
    `/open/x/${id}`,
    `/other/${id}`,
    `/${id}`,
  ]) {
    assert.equal(appUrlForPath(path), null, path);
  }
});

test('mobile detection covers iPadOS and excludes desktops', () => {
  assert.equal(isMobile('Mozilla/5.0 (iPhone; CPU iPhone OS 19_0)', 5), true);
  assert.equal(isMobile('Mozilla/5.0 (Linux; Android 15; Pixel 9)', 5), true);
  assert.equal(isMobile('Mozilla/5.0 (Macintosh; Intel Mac OS X)', 5), true);
  assert.equal(isMobile('Mozilla/5.0 (Macintosh; Intel Mac OS X)', 0), false);
  assert.equal(isMobile('Mozilla/5.0 (Windows NT 10.0; Win64)', 10), false);
});
