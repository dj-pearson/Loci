# Images that need files from this repository: one target per service in the compose
# files. The files are copied in, not bind-mounted, because Coolify does not keep the
# repository on the server and Docker replaces a missing mount source with an empty
# directory. The build context is the repository root.

FROM postgis/postgis:15-3.4-alpine AS postgres
COPY backend/init/ /docker-entrypoint-initdb.d/

# The operator's push, without the question: lists what is pending, then applies only
# that (DEPLOYMENT.md section 1.1).
FROM postgis/postgis:15-3.4-alpine AS migrate
COPY scripts/apply-migrations.sh scripts/migrate-push.sh /app/scripts/
COPY backend/migrations/ /app/backend/migrations/
USER postgres
ENTRYPOINT ["bash", "/app/scripts/migrate-push.sh", "--yes"]
CMD ["compose"]

FROM kong:3.9.5 AS kong
COPY backend/kong.yml /etc/kong/kong.template.yml
COPY backend/kong-start.sh /usr/local/bin/
ENTRYPOINT ["bash", "/usr/local/bin/kong-start.sh"]
CMD ["kong", "docker-start"]

# Same base as the database, so pg_dump always matches the server's version. The tar
# in the base image cannot store extended attributes, which is where storage-api keeps
# each recording's content type.
FROM postgis/postgis:15-3.4-alpine AS backup
RUN apk add --no-cache age rclone tar
COPY scripts/backup.sh scripts/restore.sh scripts/backup-common.sh scripts/backup-loop.sh /app/scripts/
WORKDIR /app/scripts
ENTRYPOINT ["bash", "/app/scripts/backup-loop.sh"]
CMD []
