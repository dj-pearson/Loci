#!/usr/bin/env node
/**
 * Container healthcheck. Uses node because the alpine image has no curl.
 *
 * Probes liveness, not readiness: with /api/health a storage outage marked the
 * container unhealthy, Traefik stopped routing to it, and purchase webhooks were
 * refused along with everything else.
 */
import { get } from 'node:http';

const request = get(
  { host: '127.0.0.1', port: process.env.PORT || '3000', path: '/api/health/live', timeout: 4000 },
  (response) => {
    response.resume();
    response.on('end', () => process.exit(response.statusCode === 200 ? 0 : 1));
  }
);
request.on('timeout', () => request.destroy(new Error('timeout')));
request.on('error', () => process.exit(1));
