#!/usr/bin/env node
/**
 * Checks the built site in dist/: links and assets resolve, metadata is
 * consistent, and copy that has been wrong before has not come back.
 * Run it after `npm run build`.
 */
import { existsSync, readdirSync, readFileSync } from 'node:fs';
import { dirname, join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const dist = resolve(dirname(fileURLToPath(import.meta.url)), '..', 'dist');
const SITE = 'https://lociate.app';
const problems = [];

const walk = (dir) =>
  readdirSync(dir, { withFileTypes: true }).flatMap((entry) =>
    entry.isDirectory() ? walk(join(dir, entry.name)) : [join(dir, entry.name)]
  );

if (!existsSync(dist)) {
  console.error('dist/ not found. Run "npm run build" first.');
  process.exit(1);
}

const pages = walk(dist).filter((file) => file.endsWith('.html'));
const idsIn = (html) => new Set([...html.matchAll(/\sid="([^"]+)"/g)].map((m) => m[1]));

/** The dist file a site path is served from, or null. */
function fileFor(pathname) {
  const file = join(dist, pathname, pathname.endsWith('/') ? 'index.html' : '');
  return existsSync(file) ? file : null;
}

const BANNED = [
  [/aggregateRating|ratingValue|Beta tester|What People Are Saying/i, 'review content'],
  [/Most Popular/i, 'an unsupported "Most Popular" label'],
  [/SearchAction/, 'a SearchAction (the site has no search)'],
  [/APPSTORE_ID|id0000000000|apps\.apple\.com\/app\/lociate/, 'a placeholder store link'],
  [/\b6x\b|as long as you need|no battery drain|manual sync/i, 'a claim the app does not support'],
  [/anthropic|claude/i, 'an AI provider the product does not use'],
  [/\p{Extended_Pictographic}/u, 'an emoji', /[\u00a9\u00ae]/gu],
  [/[\u200b-\u200f\u202a-\u202e\u2060-\u2064\ufeff\u00ad]/, 'an invisible character'],
];

/** Everything between two pieces of visible text: whole blocks that show none, and single tags. */
const NOT_TEXT = new RegExp(
  [...['script', 'svg', 'head'].map((tag) => `<${tag}[\\s>][\\s\\S]*?</${tag}[^>]*>`), '<[^>]+>'].join('|'),
  'gi'
);

for (const page of pages) {
  const name = relative(dist, page);
  const html = readFileSync(page, 'utf8');
  const fail = (message) => problems.push(`${name}: ${message}`);

  for (const [pattern, what, ignore] of BANNED) {
    if (pattern.test(ignore ? html.replace(ignore, '') : html)) fail(`contains ${what}`);
  }
  if (/\sstyle="|<style[\s>]/.test(html)) fail('has inline styles, which the CSP blocks');
  for (const [, attributes, body] of html.matchAll(/<script([^>]*)>([\s\S]*?)<\/script[^>]*>/gi)) {
    if (attributes.includes('ld+json')) {
      const data = JSON.parse(body);
      for (const [, url] of body.matchAll(/"(https:\/\/lociate\.app[^"]*)"/g)) {
        if (!fileFor(new URL(url).pathname)) fail(`JSON-LD points at missing ${url}`);
      }
      if (!data['@type']) fail('JSON-LD without a @type');
    } else if (!attributes.includes('src=')) {
      fail('has an inline script, which the CSP blocks');
    }
  }
  if (/<form[\s>]/.test(html)) fail('has a form, and the repo has no endpoint for one');

  const text = html.split(NOT_TEXT).join(' ');
  // A line break between a word and an {expression} loses its space in the build.
  const joined = text.match(/\p{Ll}+\d+/u);
  if (joined) fail(`has no space in "${joined[0]}"`);
  if ((text.match(/\u2014/g) ?? []).length > 1) fail('uses more than one em dash');
  if ((html.match(/<h1[\s>]/g) ?? []).length !== 1) fail('should have exactly one h1');

  const ids = idsIn(html);
  const values = [
    ...[...html.matchAll(/\s(?:href|src)="([^"]*)"/g)].map((m) => m[1]),
    ...[...html.matchAll(/<meta[^>]+content="(https:\/\/lociate\.app[^"]*)"/g)].map((m) => m[1]),
  ];
  for (const value of values) {
    if (/^(mailto:|data:)/.test(value)) continue;
    if (value.startsWith('#')) {
      if (!ids.has(value.slice(1))) fail(`links to missing ${value}`);
      continue;
    }
    const url = new URL(value.replaceAll('&amp;', '&'), `${SITE}/`);
    if (url.origin !== SITE) continue;
    if (url.pathname.startsWith('/404')) continue;
    const target = fileFor(url.pathname);
    if (!target) fail(`points at missing ${value}`);
    else if (url.hash && !idsIn(readFileSync(target, 'utf8')).has(url.hash.slice(1))) {
      fail(`links to missing ${value}`);
    }
  }

  const noindex = html.includes('content="noindex');
  const canonical = html.match(/rel="canonical" href="([^"]+)"/)?.[1];
  const expected = `${SITE}/${name.replace(/index\.html$/, '')}`;
  if (!noindex && canonical !== expected) fail(`canonical is ${canonical}, expected ${expected}`);
}

const sitemap = readFileSync(join(dist, 'sitemap-0.xml'), 'utf8');
const listed = [...sitemap.matchAll(/<loc>([^<]+)<\/loc>/g)].map((m) => m[1]);
for (const url of listed) {
  const file = fileFor(new URL(url).pathname);
  if (!url.endsWith('/') || !file) problems.push(`sitemap: ${url} is not a page`);
  else if (readFileSync(file, 'utf8').includes('content="noindex')) problems.push(`sitemap: ${url} is noindex`);
}

for (const file of ['404.html', '_headers', '_redirects', 'robots.txt', '.well-known/apple-app-site-association', '.well-known/assetlinks.json']) {
  if (!existsSync(join(dist, file))) problems.push(`missing dist/${file}`);
}
const security = fileFor('/.well-known/security.txt');
if (!security) problems.push('missing dist/.well-known/security.txt');
else {
  const text = readFileSync(security, 'utf8');
  const days = (Date.parse(text.match(/^Expires: (.+)$/m)?.[1] ?? '') - Date.now()) / 86_400_000;
  if (!/^Contact: (https|mailto):/m.test(text)) problems.push('security.txt: no contact');
  if (!(days > 0 && days < 366)) problems.push('security.txt: Expires must be within the next year');
}
const headers = readFileSync(join(dist, '_headers'), 'utf8');
for (const name of ['Content-Security-Policy', 'Strict-Transport-Security', 'X-Content-Type-Options', 'Referrer-Policy', 'Permissions-Policy']) {
  if (!headers.includes(`  ${name}: `)) problems.push(`_headers: no ${name}`);
}

if (problems.length > 0) {
  console.error(problems.join('\n'));
  process.exit(1);
}
console.log(`${pages.length} pages and ${listed.length} sitemap entries checked, no problems.`);
