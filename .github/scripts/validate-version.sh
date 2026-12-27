#!/usr/bin/env bash
# Accepts MAJOR.MINOR.PATCH and nothing else.
set -euo pipefail

if [[ ! ${1:-} =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "::error::The version must look like 1.2.3."
  exit 1
fi
echo "Version $1"
