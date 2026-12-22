#!/bin/bash
# Writes the API keys into Kong's declarative config, then starts Kong.
#
# US-248: Kong 2.8 does not expand environment variables in a declarative config, so
# mounting kong.yml directly made the literal text ${ANON_KEY} the accepted key.
#
#   kong-start.sh kong docker-start   # what the image runs
#   kong-start.sh --render            # print the config and stop
set -euo pipefail

TEMPLATE="${KONG_TEMPLATE:-/etc/kong/kong.template.yml}"

config="$(<"$TEMPLATE")"
for name in ANON_KEY SERVICE_ROLE_KEY; do
    value="${!name:-}"
    # The characters of a JWT. Anything else could change the YAML around it.
    if [[ ! "$value" =~ ^[A-Za-z0-9._-]+$ ]]; then
        echo "kong-start: $name is empty or is not a JWT" >&2
        exit 1
    fi
    config="${config//"\${$name}"/$value}"
done
# shellcheck disable=SC2016
if grep -vE '^[[:space:]]*#' <<<"$config" | grep -F '${' >&2; then
    echo "kong-start: the lines above have a placeholder nothing fills in" >&2
    exit 1
fi

if [ "${1:-}" = "--render" ]; then
    printf '%s\n' "$config"
    exit 0
fi

export KONG_DECLARATIVE_CONFIG="${KONG_DECLARATIVE_CONFIG:-/tmp/kong.yml}"
(umask 077 && printf '%s\n' "$config" >"$KONG_DECLARATIVE_CONFIG")
exec /docker-entrypoint.sh "$@"
