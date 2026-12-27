#!/usr/bin/env bash
# Selects an Xcode whose iOS SDK is new enough for App Store Connect, or fails.
#
#   select-xcode.sh <minimum-sdk-major>
#
# Keeps the runner's default Xcode when it qualifies, otherwise takes the newest
# installed one that does. Exports DEVELOPER_DIR for later steps.
set -euo pipefail

minimum=$1
applications=${XCODE_APPLICATIONS_DIR:-/Applications}

sdk_major() {
  local version
  version=$(xcrun --sdk iphoneos --show-sdk-version 2>/dev/null) || version=0
  echo "${version%%.*}"
}

major=$(sdk_major)
if [ "$major" -lt "$minimum" ]; then
  while IFS= read -r app; do
    candidate=$(DEVELOPER_DIR="$app/Contents/Developer" sdk_major)
    if [ "$candidate" -ge "$minimum" ]; then
      export DEVELOPER_DIR="$app/Contents/Developer"
      major=$candidate
      break
    fi
  done < <(find "$applications" -maxdepth 1 -name 'Xcode*.app' | sort -rV)
fi

if [ "$major" -lt "$minimum" ]; then
  echo "::error::The iOS SDK on this runner is $major. App Store Connect needs $minimum or later."
  find "$applications" -maxdepth 1 -name 'Xcode*.app'
  exit 1
fi

if [ -n "${DEVELOPER_DIR:-}" ] && [ -n "${GITHUB_ENV:-}" ]; then
  echo "DEVELOPER_DIR=$DEVELOPER_DIR" >> "$GITHUB_ENV"
fi
echo "Using the iOS $major SDK"
xcodebuild -version
