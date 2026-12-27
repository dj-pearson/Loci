import assert from 'node:assert/strict';
import { test } from 'node:test';
import { resolveStoreLinks } from '../src/lib/store-links.ts';

test('no settings means no links', () => {
  assert.deepEqual(resolveStoreLinks(undefined, ' '), {
    appStoreId: null,
    appStoreUrl: null,
    reviewUrl: null,
    playStoreUrl: null,
  });
});

test('valid settings produce store links', () => {
  const play =
    'https://play.google.com/store/apps/details?id=app.lociate.android';
  const links = resolveStoreLinks('1234567890', play);
  assert.equal(links.appStoreUrl, 'https://apps.apple.com/app/id1234567890');
  assert.equal(links.playStoreUrl, play);
});

test('placeholders and malformed values fail the build', () => {
  for (const id of ['APPSTORE_ID', 'id1234567890', '0000000000', '12']) {
    assert.throws(() => resolveStoreLinks(id, undefined), /numeric/, id);
  }
  assert.throws(() => resolveStoreLinks(undefined, 'https://example.com/app'));
});
