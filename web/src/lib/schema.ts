import { SITE_URL } from '../config';

/** WebPage structured data. `path` must start and end with a slash. */
export function webPage(path: string, name: string, description: string) {
  return {
    '@context': 'https://schema.org',
    '@type': 'WebPage',
    name,
    description,
    url: `${SITE_URL}${path}`,
    isPartOf: { '@type': 'WebSite', name: 'Lociate', url: `${SITE_URL}/` },
  };
}
