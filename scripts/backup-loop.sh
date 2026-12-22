#!/bin/bash
# backup-loop.sh - runs backup.sh once a day inside the `backup` container (US-250).
#
#   backup-loop.sh                 run forever
#   backup-loop.sh --healthcheck   exit 0 if a backup from the last 26 hours exists
#
# The newest backup in BACKUP_REMOTE decides when the next one is due, so a redeploy
# neither skips a day nor makes an extra copy. A failure is retried every hour.
#
# With BACKUP_REMOTE or BACKUP_AGE_RECIPIENT unset there are no backups. The container
# stays up and reports itself unhealthy, because that must not look normal.

set -uo pipefail

SCRIPTS="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=scripts/backup-common.sh
source "$SCRIPTS/backup-common.sh"

# Written after every look at the remote, so the health check costs no request.
NEWEST_FILE=/tmp/newest-backup

age_of_newest() {
    local newest
    newest="$(cat "$NEWEST_FILE" 2>/dev/null)"
    if [ -n "$newest" ]; then echo $(($(date -u +%s) - newest)); else echo 999999999; fi
}

if [ "${1:-}" = "--healthcheck" ]; then
    [ "$(age_of_newest)" -lt $((26 * 3600)) ]
    exit
fi

trap 'exit 0' TERM INT
pause() { sleep "$1" & wait $!; }

if [ -z "${BACKUP_REMOTE:-}" ] || [ -z "${BACKUP_AGE_RECIPIENT:-}" ]; then
    echo "BACKUPS ARE OFF: set BACKUP_REMOTE and BACKUP_AGE_RECIPIENT (LAUNCH_RUNBOOK.md section 8.7)" >&2
    while true; do pause 3600; done
fi

refresh() {
    local names newest
    names="$(remote_list)" || return 1
    newest="$(tail -n 1 <<<"$names")"
    if [ -n "$newest" ]; then newest="$(backup_epoch "$newest")"; fi
    echo "$newest" >"$NEWEST_FILE"
}

if ! is_rclone; then mkdir -p "$BACKUP_REMOTE"; fi
while true; do
    wait_for=900
    refresh || echo "backup-loop: cannot list $BACKUP_REMOTE" >&2
    if [ "$(age_of_newest)" -ge $((24 * 3600)) ]; then
        if ! { bash "$SCRIPTS/backup.sh" && refresh; }; then wait_for=3600; fi
    fi
    pause "$wait_for"
done
