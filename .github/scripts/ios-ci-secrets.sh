#!/usr/bin/env bash
# Writes BuildSecrets.swift for CI, with inert values for anything that is not set.
# The release workflows call generate-secrets.sh directly and have no such fallback.
set -euo pipefail

export SUPABASE_URL="${SUPABASE_URL:-http://localhost:54321}"
export SUPABASE_ANON_KEY="${SUPABASE_ANON_KEY:-ci-placeholder-anon-key}"
export REVENUECAT_API_KEY="${REVENUECAT_API_KEY:-appl_ci_placeholder}"
export TELEMETRYDECK_APP_ID="${TELEMETRYDECK_APP_ID:-ci-placeholder}"
bash "$(dirname "$0")/../../scripts/generate-secrets.sh" --ios
