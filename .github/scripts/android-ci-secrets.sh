#!/usr/bin/env bash
# Writes android/local.properties for CI. A pull request from a fork cannot read
# secrets, so anything missing gets a value that builds but reaches no real service.
# android-release.yml calls generate-secrets.sh directly and has no such fallback.
set -euo pipefail

export SUPABASE_URL="${SUPABASE_URL:-https://ci.invalid}"
export SUPABASE_ANON_KEY="${SUPABASE_ANON_KEY:-ci-anon-key}"
export MAPS_API_KEY="${MAPS_API_KEY:-ci-maps-key}"
bash "$(dirname "$0")/../../scripts/generate-secrets.sh" --android
