#!/usr/bin/env bash
# supabase-swift pulls in swift-issue-reporting, which uses `internal import` and so
# needs Swift 6. An older toolchain fails with about 90 access-level errors; this says
# what is wrong in one line instead.
set -euo pipefail

xcodebuild -version
version=$(swift --version 2>&1)
echo "$version"
major=$(printf '%s\n' "$version" | sed -n 's/.*Swift version \([0-9]*\).*/\1/p' | head -1)
if [ "${major:-0}" -lt 6 ]; then
  echo "::error::Swift ${major:-unknown} is too old. swift-issue-reporting requires Swift 6."
  find /Applications -maxdepth 1 -name 'Xcode*.app'
  exit 1
fi
