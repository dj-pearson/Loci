#!/bin/bash
# generate-backend-env.sh - prints backend/.env.example with fresh secrets filled in.
#
#   scripts/generate-backend-env.sh --local > backend/.env   # docker-compose.yml
#   scripts/generate-backend-env.sh                          # values for Coolify
#
# Everything is generated on this machine with openssl; nothing is pasted into a
# website. Running it again makes new secrets, which signs out every user and needs a new
# ANON_KEY in the apps, so never replace the .env of a live server with a second run.

set -euo pipefail

api_url=""
case "${1:-}" in
    --local) api_url="http://localhost:8000" ;;
    "") ;;
    *) echo "Usage: $0 [--local]" >&2; exit 2 ;;
esac

EXAMPLE="$(cd "$(dirname "$0")/.." && pwd)/backend/.env.example"

base64url() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }

# An HS256 JWT for one of the API roles, valid for 10 years.
api_key() {
    local now body
    now="$(date +%s)"
    body="$(printf '{"alg":"HS256","typ":"JWT"}' | base64url)"
    body="$body.$(printf '{"role":"%s","iss":"supabase","iat":%d,"exp":%d}' \
        "$1" "$now" $((now + 315360000)) | base64url)"
    printf '%s.%s' "$body" \
        "$(printf '%s' "$body" | openssl dgst -sha256 -hmac "$jwt_secret" -binary | base64url)"
}

jwt_secret="$(openssl rand -hex 64)"

while IFS= read -r line; do
    case "$line" in
        POSTGRES_PASSWORD=) line+="$(openssl rand -hex 32)" ;;
        JWT_SECRET=) line+="$jwt_secret" ;;
        ANON_KEY=) line+="$(api_key anon)" ;;
        SERVICE_ROLE_KEY=) line+="$(api_key service_role)" ;;
        REVENUECAT_WEBHOOK_SECRET=) line+="$(openssl rand -hex 32)" ;;
        INTERNAL_JOB_TOKEN=) line+="$(openssl rand -hex 32)" ;;
        API_EXTERNAL_URL=*) line="API_EXTERNAL_URL=${api_url:-${line#*=}}" ;;
    esac
    printf '%s\n' "$line"
done <"$EXAMPLE"
