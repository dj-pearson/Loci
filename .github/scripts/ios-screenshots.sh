#!/bin/bash
# Photographs the main screens on simulators: light, dark, and the largest text size on
# the smallest iPhone. Fails if the app stops on one of them, or never gets there.
#
#   ios-screenshots.sh <phone|small> <Lociate.app built for the simulator, Debug> <output directory>
#
# The app opens each screen itself, with sample data. See Lociate/Utilities/DemoMode.swift.
set -euo pipefail

set="$1"
app="$2"
out="$3"
bundle_id=app.lociate.ios

all=(map emptyMap list emptyList detail sharedDetail otherAccountDetail archive settings paywall
  record recording review placePin edit account household createHousehold joinHousehold
  alertSettings securityLog signIn signUp checkEmail onboarding onboardingLocation
  onboardingEnd locked recovery)
dark=(map list emptyList detail settings paywall recording review edit account household
  signIn onboarding locked)
largest=(map list detail otherAccountDetail settings paywall record recording review edit account household
  createHousehold joinHousehold signIn signUp checkEmail alertSettings onboarding
  onboardingLocation onboardingEnd locked recovery)

boot() { # name, device type
  local udid
  udid=$(xcrun simctl create "$1" "$2")
  xcrun simctl boot "$udid"
  xcrun simctl bootstatus "$udid" > /dev/null
  xcrun simctl status_bar "$udid" override --time 9:41 --batteryState charged --batteryLevel 100
  xcrun simctl location "$udid" set 51.5072,-0.1276
  xcrun simctl install "$udid" "$app"
  xcrun simctl privacy "$udid" grant location-always "$bundle_id"
  echo "$udid"
}

shoot() { # udid, folder, seconds to wait, screens...
  local udid="$1" folder="$out/$2" delay="$3" screen tier pid ready seconds
  shift 3
  mkdir -p "$folder"
  # The app writes the name of the screen here once it is showing it.
  ready="$(xcrun simctl get_app_container "$udid" "$bundle_id" data)/tmp/demo-ready"
  for screen in "$@"; do
    tier=family
    if [ "$screen" = paywall ]; then tier=free; fi
    rm -f "$ready"
    pid=$(xcrun simctl launch --terminate-running-process "$udid" "$bundle_id" \
      -demo "$screen" -loci_has_completed_onboarding YES -loci_last_known_tier "$tier" \
      | sed 's/.*: //')
    for ((seconds = 0; seconds < 90; seconds++)); do
      if [ "$(cat "$ready" 2> /dev/null)" = "$screen" ] || ! ps -p "$pid" > /dev/null; then break; fi
      sleep 1
    done
    sleep "$delay"
    echo "$(date +%T) $folder/$screen"
    xcrun simctl io "$udid" screenshot "$folder/$screen.png" > /dev/null 2>&1
    sips -Z 1400 "$folder/$screen.png" > /dev/null
    if ! ps -p "$pid" > /dev/null; then
      echo "::error::The app stopped while showing $screen ($folder)."
      return 1
    fi
    if [ ! -f "$ready" ]; then
      echo "::error::The app never showed $screen ($folder)."
      return 1
    fi
  done
}

case "$set" in
  phone)
    phone=$(boot "Screenshots" "iPhone 17")
    # The first launch of a new simulator is slow, and the map has tiles to load.
    shoot "$phone" light 20 map
    shoot "$phone" light 5 "${all[@]}"
    xcrun simctl ui "$phone" appearance dark
    shoot "$phone" dark 5 "${dark[@]}"
    xcrun simctl shutdown "$phone"
    ;;
  small)
    small=$(boot "Screenshots small" "iPhone SE (3rd generation)")
    xcrun simctl ui "$small" content_size accessibility-extra-extra-extra-large
    shoot "$small" largest-text 20 list
    shoot "$small" largest-text 5 "${largest[@]}"
    xcrun simctl shutdown "$small"
    ;;
  *)
    echo "::error::Unknown set: $set"
    exit 1
    ;;
esac
