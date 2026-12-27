#!/usr/bin/env bash
# Posts one line of text to SLACK_WEBHOOK_URL, or does nothing when it is unset.
set -euo pipefail

if [ -z "${SLACK_WEBHOOK_URL:-}" ]; then
  echo "SLACK_WEBHOOK_URL is not set; skipping the notification."
  exit 0
fi
jq -n --arg text "$1" '{text: $text}' |
  curl -fsS -X POST -H 'Content-Type: application/json' --data-binary @- "$SLACK_WEBHOOK_URL"
