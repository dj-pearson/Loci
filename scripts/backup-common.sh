# shellcheck shell=bash
# Shared by backup.sh, restore.sh and backup-loop.sh. Sourced, never run.
#
# Where backups are kept:
#   BACKUP_REMOTE   an rclone path such as offsite:my-bucket/lociate, or a directory.
#                   A value with a colon is rclone's.

BACKUP_NAME_PATTERN='^lociate-[0-9]{8}T[0-9]{6}Z\.tar\.age$'

is_rclone() { [[ "$BACKUP_REMOTE" == *:* ]]; }

# Only names this tool wrote, oldest first, so nothing else in the bucket is touched.
remote_list() {
    local names
    if is_rclone; then
        names="$(rclone lsf --files-only "$BACKUP_REMOTE")" || return 1
    else
        names="$(ls -1 "$BACKUP_REMOTE")" || return 1
    fi
    grep -E "$BACKUP_NAME_PATTERN" <<<"$names" | sort || true
}

# The file appears under its final name only when all of it has arrived.
remote_put() {
    local file="$1" name="$2"
    if is_rclone; then
        rclone copyto "$file" "$BACKUP_REMOTE/$name"
    elif ! { cp "$file" "$BACKUP_REMOTE/incoming.partial" \
        && mv "$BACKUP_REMOTE/incoming.partial" "$BACKUP_REMOTE/$name"; }; then
        find "$BACKUP_REMOTE" -maxdepth 1 -type f -name incoming.partial -delete
        return 1
    fi
}

remote_get() {
    local name="$1" file="$2"
    if is_rclone; then
        rclone copyto "$BACKUP_REMOTE/$name" "$file"
    else
        cp "$BACKUP_REMOTE/$name" "$file"
    fi
}

# Refuses anything that is not a backup's name, so an empty or wrong value cannot
# reach the delete.
remote_delete() {
    local name="$1"
    [[ "$name" =~ $BACKUP_NAME_PATTERN ]] || return 1
    if is_rclone; then
        rclone deletefile "$BACKUP_REMOTE/$name"
    else
        find "$BACKUP_REMOTE" -maxdepth 1 -type f -name "$name" -delete
    fi
}

# Seconds since 1970 for a backup's name. Works with GNU and busybox date.
backup_epoch() {
    local t="${1#lociate-}"
    date -u -d "${t:0:4}-${t:4:2}-${t:6:2} ${t:9:2}:${t:11:2}:${t:13:2}" +%s
}

backup_week() {
    local t="${1#lociate-}"
    date -u -d "${t:0:4}-${t:4:2}-${t:6:2} 00:00:00" +%G-%V
}

# One line per table: its name, a tab, its row count. Extension tables are left out
# because CREATE EXTENSION refills them.
# shellcheck disable=SC2034
ROW_COUNTS_SQL="
SELECT format('%I.%I', n.nspname, c.relname) || E'\t' ||
       (xpath('/row/c/text()', query_to_xml(
           format('SELECT count(*) AS c FROM %I.%I', n.nspname, c.relname), false, true, '')))[1]::text
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE c.relkind = 'r'
  AND n.nspname <> 'information_schema' AND n.nspname !~ '^pg_'
  AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.objid = c.oid AND d.deptype = 'e')
ORDER BY 1"
