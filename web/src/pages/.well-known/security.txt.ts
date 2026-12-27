import type { APIRoute } from 'astro';
import { CONTACT_EMAIL, SITE_URL } from '../../config';

const DAY = 24 * 60 * 60 * 1000;

/**
 * RFC 9116. Expires is required and should be less than a year away, so it is set at
 * build time and every deploy renews it.
 */
export const GET: APIRoute = () => {
  const lines = [
    'Contact: https://github.com/dj-pearson/Loci/security/advisories/new',
    `Contact: mailto:${CONTACT_EMAIL}`,
    `Expires: ${new Date(Date.now() + 360 * DAY).toISOString()}`,
    'Preferred-Languages: en',
    `Canonical: ${SITE_URL}/.well-known/security.txt`,
    'Policy: https://github.com/dj-pearson/Loci/blob/master/SECURITY.md',
  ];
  return new Response(`${lines.join('\n')}\n`, { headers: { 'Content-Type': 'text/plain; charset=utf-8' } });
};
