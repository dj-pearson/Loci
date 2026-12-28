#!/bin/bash
# migrate-push.sh: push new migrations to one environment, after showing what they are.
#
# Usage
#   DATABASE_URL=postgres://user:pass@host:port/db scripts/migrate-push.sh <env>
#   scripts/migrate-push.sh --yes <env>        apply without asking (deploys, CI)
#
#   <env> names the target, such as production, staging or local. It is printed with the
#   connection (password hidden) and, without --yes, has to be typed back to confirm.
#   The connection is DATABASE_URL, or the PG* variables when DATABASE_URL is not set.
#
# Steps
#   1. scripts/apply-migrations.sh --dry-run: lists the pending files. It stops here,
#      changing nothing, if an applied file has been edited since.
#   2. Nothing pending: done. Otherwise ask (unless --yes).
#   3. scripts/apply-migrations.sh: applies only the pending files, each in its own
#      transaction with its ledger row, under the runner's lock.
#
# The compose `migrate` service runs `migrate-push.sh --yes compose` on every deploy.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
RUNNER="$SCRIPT_DIR/apply-migrations.sh"

usage() {
    sed -n '/^# Usage/,/^# Steps/p' "$0" | sed '$d; s/^# \{0,1\}//' >&2
    exit 2
}

yes=0
target=""
while [ $# -gt 0 ]; do
    case "$1" in
        --yes|-y) yes=1 ;;
        -h|--help) usage ;;
        -*) echo "Unknown option: $1" >&2; usage ;;
        *) [ -z "$target" ] || usage; target="$1" ;;
    esac
    shift
done
[ -n "$target" ] || usage
[[ "$target" =~ ^[A-Za-z0-9_.-]+$ ]] || { echo "The environment name must be a plain word: $target" >&2; exit 2; }

if [ -n "${DATABASE_URL:-}" ]; then
    # Hide the password in postgres://user:password@host/db.
    where="$(sed -E 's#^([a-z]+://[^:/@]*):[^@]*@#\1:***@#' <<<"$DATABASE_URL")"
elif [ -n "${PGHOST:-}${PGDATABASE:-}" ]; then
    where="host=${PGHOST:-local socket} port=${PGPORT:-5432} dbname=${PGDATABASE:-${PGUSER:-}} user=${PGUSER:-$(id -un)}"
else
    echo "Set DATABASE_URL (or PGHOST and PGDATABASE) to the $target database." >&2
    exit 2
fi

echo "==> Migration push to $target: $where"
echo ""
plan="$(bash "$RUNNER" --dry-run)" || exit 1
echo "$plan"

if [[ "$plan" == "Up to date"* ]]; then
    exit 0
fi

if [ "$yes" -ne 1 ]; then
    if [ ! -t 0 ]; then
        echo "" >&2
        echo "Not a terminal, so nobody can confirm. Pass --yes to apply without asking." >&2
        exit 1
    fi
    echo ""
    read -r -p "Apply these to $target? Type '$target' to continue: " answer
    if [ "$answer" != "$target" ]; then
        echo "Nothing applied."
        exit 1
    fi
fi

echo ""
echo "==> Applying to $target"
bash "$RUNNER"
