#!/usr/bin/env bash
# Fails, naming every one, when a required secret is empty.
#
#   require-secrets.sh NAME...
#
# The step passes each secret in as an environment variable of the same name. Run it
# first, so a missing value stops the job before the half-hour wait for CI and the archive.
set -euo pipefail

missing=()
for name in "$@"; do
  if [ -z "${!name:-}" ]; then
    missing+=("$name")
  fi
done

if [ "${#missing[@]}" -gt 0 ]; then
  echo "::error::Missing GitHub secrets: ${missing[*]}. Add them under Settings > Secrets and variables > Actions; DEPLOYMENT.md section 6 says what goes in each."
  exit 1
fi
echo "All $# required secrets are set."
