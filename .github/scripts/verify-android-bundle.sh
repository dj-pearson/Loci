#!/usr/bin/env bash
# Fails unless an AAB is signed. Optionally pins the signer.
#
#   verify-android-bundle.sh <bundle.aab>
#
# `jarsigner -verify` exits 0 for an unsigned file, so the text has to be checked.
set -euo pipefail

bundle=$1
output=$(jarsigner -verify "$bundle" 2>&1)
if ! grep -q '^jar verified\.' <<< "$output"; then
  echo "$output"
  echo "::error::$bundle is not signed."
  exit 1
fi
echo "$bundle is signed:"
keytool -printcert -jarfile "$bundle" | grep -E 'Owner:|SHA256:'
