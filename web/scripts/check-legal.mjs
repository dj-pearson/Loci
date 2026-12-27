#!/usr/bin/env node
/**
 * Refuses a production build while a fact in web/src/legal.ts is empty.
 *
 * The privacy policy and the terms name the legal entity, its postal address, the
 * governing state, the server's country and the email provider. Publishing them with a
 * blank is worse than not deploying, so a Pages build (CF_PAGES=1) or NODE_ENV=production
 * stops here. A local build only warns, and the pages fall back to general wording.
 *
 * Node strips the types from legal.ts, which is why that file imports nothing.
 */

import { missingLegalFacts } from '../src/legal.ts';

const isProduction =
  process.env.CF_PAGES === '1' || process.env.NODE_ENV === 'production';

const missing = missingLegalFacts();

if (missing.length === 0) {
  console.log('[legal] every fact in src/legal.ts is set');
} else if (isProduction) {
  console.error(
    `[legal] Not set in web/src/legal.ts: ${missing.join(', ')}. The privacy policy and ` +
      `the terms need them before the site is published. Fill them in and commit.`
  );
  process.exit(1);
} else {
  console.warn(
    `[legal] Not set in web/src/legal.ts: ${missing.join(', ')}. This build uses general ` +
      `wording; a production build stops until they are set.`
  );
}
