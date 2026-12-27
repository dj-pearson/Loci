import { describe, expect, it } from 'vitest';
import { createApp } from '../src/app.js';
import { read } from './helpers/files.js';

// US-250: the runbook once sent operators to four routes that did not exist.
const routes = new Set(createApp().routes.filter((r) => r.method !== 'ALL').map((r) => `${r.method} ${r.path}`));
const paths = new Set([...routes].map((route) => route.split(' ')[1]));

describe('operator docs', () => {
  it.each(['LAUNCH_RUNBOOK.md', 'LAUNCH_CHECKLIST.md', 'DEPLOYMENT.md'])('%s names only real routes', (file) => {
    // Section 4 of the checklist is generated and quotes old findings.
    const text = read(file).replace(/^## 4\. Known gaps[\s\S]*?(?=^## 5\. )/m, '');
    const named = [...text.matchAll(/(?:\b(GET|POST) )?(?<![\w-])(?:https:\/\/[\w.<>-]+)?(\/api\/[a-z][a-z/-]*[a-z])/g)];
    if (file !== 'DEPLOYMENT.md') expect(named.length).toBeGreaterThan(2);
    const unknown = named.filter(([, method, path]) =>
      method ? !routes.has(`${method} ${path}`) : !paths.has(path)
    );
    expect(unknown.map((match) => match[0])).toEqual([]);
  });

  it('LAUNCH_RUNBOOK.md lists every route', () => {
    const text = read('LAUNCH_RUNBOOK.md');
    // The invite routes share a table row that names the last segment only.
    const missing = [...paths].filter(
      (path) => !text.includes(path) && !text.includes(`\`/${path.split('/').at(-1)}\``)
    );
    expect(missing).toEqual([]);
  });
});
