import { defineConfig } from 'astro/config';
import sitemap from '@astrojs/sitemap';
import tailwindcss from '@tailwindcss/vite';

export default defineConfig({
  site: 'https://lociate.app',
  output: 'static',
  // Cloudflare Pages serves dist/x/index.html at /x/ and redirects /x to it, so
  // every canonical, link and sitemap entry uses the trailing slash.
  trailingSlash: 'always',
  build: {
    format: 'directory',
    // The CSP in public/_headers allows neither inline styles nor inline scripts.
    inlineStylesheets: 'never',
  },
  integrations: [
    sitemap({ filter: (page) => new URL(page).pathname !== '/open/' }),
  ],
  vite: {
    plugins: [tailwindcss()],
    build: { assetsInlineLimit: 0 },
  },
});
