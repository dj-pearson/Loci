#!/usr/bin/env bash
# Takes the App Store screenshots with LociateUITests/StoreScreenshotTests and files them
# where fastlane deliver looks: Lociate/fastlane/screenshots/en-US/<device>-<nn>-<screen>.png.
# deliver tells the devices apart by image size and orders each device's by file name.
# Checks each one is the size the App Store takes. Needs a Mac with Xcode and these
# simulators:
#
#   xcrun simctl create "LO iPhone 6.9" com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro-Max
#   xcrun simctl create "LO iPad 13" com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M5-12GB
#
# Usage: scripts/export-screenshots.sh [iphone|ipad ...]   (both by default)
#   DERIVED_DATA   where xcodebuild builds (default: build/DerivedData)
#   SKIP_BUILD=1   reuse what's already built there
#
# Builds Debug, which has the sample screens (Lociate/Utilities/DemoMode.swift), signed ad
# hoc so no team is needed. One simulator runs at a time, and each is shut down afterwards.
set -euo pipefail

cd "$(dirname "$0")/.."
PROJECT=Lociate/Lociate.xcodeproj
BUNDLE_ID=app.lociate.ios
OUT=Lociate/fastlane/screenshots/en-US
DERIVED_DATA=${DERIVED_DATA:-build/DerivedData}
# Where DemoMode pins its notes (DemoMode.here), so the map shows "you" among them.
LOCATION=51.5072,-0.1276
SIGNING=(CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= PROVISIONING_PROFILE_SPECIFIER=)
WORK=$(mktemp -d "${TMPDIR:-/tmp}/lo-screenshots.XXXXXX")
failed=0
# Kept when something failed, for its logs and results.
trap 'if [ $? = 0 ]; then rm -rf "$WORK"; else echo "Logs and results are in $WORK" >&2; fi' EXIT

simulator() { case $1 in iphone) echo "LO iPhone 6.9" ;; ipad) echo "LO iPad 13" ;; *) return 1 ;; esac; }
size() { case $1 in iphone) echo "1320x2868" ;; ipad) echo "2064x2752" ;; esac; }

DEVICES=("$@")
[ ${#DEVICES[@]} -gt 0 ] || DEVICES=(iphone ipad)
for device in "${DEVICES[@]}"; do
    simulator "$device" >/dev/null || { echo "Unknown device '$device': use iphone or ipad" >&2; exit 2; }
    xcrun simctl list devices available | grep -qF "$(simulator "$device") (" \
        || { echo "No simulator named '$(simulator "$device")'; see the top of $0" >&2; exit 2; }
done
[ -f Lociate/Configuration/BuildSecrets.swift ] \
    || { echo "Lociate/Configuration/BuildSecrets.swift is missing: run .github/scripts/ios-ci-secrets.sh" >&2; exit 2; }

if [ "${SKIP_BUILD:-}" != 1 ]; then
    echo "Building..."
    xcodebuild build-for-testing -project "$PROJECT" -scheme Lociate -configuration Debug \
        -destination "platform=iOS Simulator,name=$(simulator "${DEVICES[0]}")" \
        -derivedDataPath "$DERIVED_DATA" "${SIGNING[@]}" -quiet
fi

for device in "${DEVICES[@]}"; do
    name=$(simulator "$device")
    result="$WORK/$device.xcresult"
    echo "Taking the $name screenshots..."

    xcrun simctl boot "$name" 2>/dev/null || true
    xcrun simctl bootstatus "$name" -b >/dev/null
    xcrun simctl status_bar "$name" override --time 9:41 --batteryState charged --batteryLevel 100 \
        --cellularBars 4 --wifiBars 3
    xcrun simctl location "$name" set "$LOCATION"
    # Asked for before the app is installed too, so no permission prompt covers a screen.
    xcrun simctl privacy "$name" grant location-always "$BUNDLE_ID" || true
    status=0
    TEST_RUNNER_LOCIATE_SCREENSHOTS=1 xcodebuild test-without-building -project "$PROJECT" -scheme Lociate \
        -destination "platform=iOS Simulator,name=$name" -derivedDataPath "$DERIVED_DATA" \
        -only-testing:LociateUITests/StoreScreenshotTests -resultBundlePath "$result" \
        "${SIGNING[@]}" > "$WORK/$device.log" 2>&1 || status=$?
    xcrun simctl status_bar "$name" clear || true
    xcrun simctl location "$name" clear || true
    xcrun simctl shutdown "$name" || true
    if [ "$status" != 0 ]; then
        grep -E "error:|Test Case .* failed" "$WORK/$device.log" >&2 || tail -20 "$WORK/$device.log" >&2
        echo "The $name screenshots failed; nothing in $OUT was changed" >&2
        failed=1
        continue
    fi

    xcrun xcresulttool export attachments --path "$result" --output-path "$WORK/$device"
    mkdir -p "$OUT"
    rm -f "$OUT/$device"-*.png
    # The manifest maps each exported file to the name the test gave it. xcresulttool
    # can add a number and a UUID to that name, so match the "nn-screen" part.
    python3 -I - "$WORK/$device" "$OUT" "$device" <<'EOF'
import json, re, shutil, sys
source, target, device = sys.argv[1:]
found = 0
for test in json.load(open(f"{source}/manifest.json")):
    for attachment in test.get("attachments", []):
        name = attachment.get("suggestedHumanReadableName", "")
        match = re.match(r"(\d\d-[a-z0-9-]+?)(?:_\d+)?(?:_[0-9A-F-]{36})?(?:\.png)?$", name)
        if not match:
            continue
        shutil.copy(f"{source}/{attachment['exportedFileName']}", f"{target}/{device}-{match.group(1)}.png")
        found += 1
if not found:
    sys.exit(f"No screenshots in {source}/manifest.json")
EOF

    want=$(size "$device")
    for png in "$OUT/$device"-*.png; do
        got=$(sips -g pixelWidth -g pixelHeight "$png" | awk '/pixelWidth/ {w=$2} /pixelHeight/ {h=$2} END {print w "x" h}')
        if [ "$got" != "$want" ]; then
            echo "$png is $got; the App Store wants $want" >&2
            failed=1
        fi
    done
    echo "$(find "$OUT" -maxdepth 1 -name "$device-*.png" | wc -l | tr -d ' ') screenshots in $OUT"
done
exit $failed
