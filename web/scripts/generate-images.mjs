#!/usr/bin/env node
/**
 * Renders the raster images the site needs into public/. The output is
 * committed, because it only changes when the artwork does.
 *
 *   npm run images              write the files
 *   npm run images -- --check   fail if a committed file no longer matches
 */
import { readFileSync, writeFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import sharp from 'sharp';
import { buildTown } from '../src/lib/town.ts';

const web = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const check = process.argv.includes('--check');

const appIcon = readFileSync(resolve(web, '../design/AppIcon.svg'), 'utf8');
// iOS rounds touch icons itself, and transparent corners would turn black.
const squareIcon = appIcon.replace(/ rx="224"/, '');
if (squareIcon === appIcon) {
  throw new Error('design/AppIcon.svg changed: its corner radius was not found');
}

function ogImage() {
  const text = readFileSync(resolve(web, 'assets/og-text.svg'), 'utf8');
  const outlines = `<g fill="#0f1b33">${text.match(/<path[^>]*\/>/g).join('')}</g>`;
  // The slice of town shown on the right: world x 640-1840, y 80-710.
  const town = buildTown([{ x: 1100, y: 60, w: 760, h: 680 }]);
  const mark = readFileSync(resolve(web, 'public/favicon.svg'), 'utf8');
  const icon = mark.replace('<svg ', '<svg x="64" y="76" width="54" height="54" ');
  return `<svg xmlns="http://www.w3.org/2000/svg" width="1200" height="630" viewBox="0 0 1200 630">
    <defs>
      <clipPath id="land"><path d="${town.land}"/></clipPath>
      <clipPath id="north"><path d="${town.northSide}"/></clipPath>
      <clipPath id="south"><path d="${town.southSide}"/></clipPath>
    </defs>
    <rect width="1200" height="630" fill="#d5e3f7"/>
    <g transform="translate(-590 -80)">
      <g fill="none" stroke="#c3d6f1" stroke-width="1.5">${town.depth.map((d) => `<path d="${d}"/>`).join('')}</g>
      <path d="${town.land}" fill="#e9eef5"/>
      <g clip-path="url(#land)">
        <path d="${town.buildings}" fill="#dbe3ee"/>
        <g fill="none" stroke="#fff">
          <g clip-path="url(#north)"><path stroke-width="8" d="${town.north.minor}"/><path stroke-width="14" d="${town.north.major}"/></g>
          <g clip-path="url(#south)"><path stroke-width="8" d="${town.south.minor}"/><path stroke-width="14" d="${town.south.major}"/></g>
          <path stroke-width="22" d="${town.avenue}"/><path stroke-width="12" d="${town.esplanade}"/>
        </g>
        <path d="${town.shore}" fill="none" stroke="#c3d6f1" stroke-width="6"/>
      </g>
      <circle cx="1505" cy="385" r="155" fill="#2563eb" fill-opacity="0.12" stroke="#2563eb" stroke-width="3"/>
      <g transform="translate(1505 400) scale(2)">
        <ellipse rx="9" ry="3.5" fill="#0f1b33" fill-opacity="0.28"/>
        <path d="M0 0C0 0 -23 -26 -23 -41A23 23 0 0 1 23 -41C23 -26 0 0 0 0Z" fill="#2563eb" stroke="#fff" stroke-width="2.5"/>
        <circle cy="-41" r="8.5" fill="#fff"/>
      </g>
    </g>
    ${icon}
    ${outlines}
  </svg>`;
}

const outputs = [
  ['og-image.png', ogImage(), 1200, 630],
  ['apple-touch-icon.png', squareIcon, 180, 180],
  ['logo.png', squareIcon, 512, 512],
];

let stale = false;
for (const [name, svg, width, height] of outputs) {
  const file = resolve(web, 'public', name);
  const image = sharp(Buffer.from(svg)).resize(width, height).flatten({ background: '#ffffff' });
  if (!check) {
    writeFileSync(file, await image.png({ compressionLevel: 9, palette: true }).toBuffer());
    console.log(`wrote public/${name} (${width}x${height})`);
    continue;
  }
  const fresh = await image.removeAlpha().raw().toBuffer();
  const committed = await sharp(file).removeAlpha().raw().toBuffer();
  let total = 0;
  for (let i = 0; i < fresh.length; i++) total += Math.abs(fresh[i] - (committed[i] ?? 255));
  // Rasterisers round edges differently; changed artwork moves this far more.
  const ok = fresh.length === committed.length && total / fresh.length < 1.5;
  console.log(`${ok ? 'ok   ' : 'STALE'} public/${name}`);
  stale ||= !ok;
}
if (stale) {
  console.error('Run "npm run images" and commit the result.');
  process.exit(1);
}
