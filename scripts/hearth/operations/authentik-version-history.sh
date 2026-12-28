#!/usr/bin/env bash
# =============================================================================
# Hearth: Authentik's version history and its newest migrations.
#
#   authentik-version-history.sh   (no arguments)
#
# Authentik refuses to migrate when the newest row of
# authentik_version_history (by timestamp) is more than one release line
# behind the image ("Major version skips are not allowed"). Shows the
# running Authentik containers, the rows by timestamp and by id (insert
# order), the rows per version, the last Django migrations (the schema the
# database really has) and the database time. Read it before an Authentik
# upgrade.
#
# Stops nothing, changes nothing. Run by "26 - Hearth - Operations"
# (.github/workflows/hearth-operations.yml) through scripts/run-remote.sh.
# =============================================================================
set -euo pipefail

q() { docker exec "$AUTHENTIK_DB_CONTAINER" psql -U authentik -d authentik -c "$1"; }
qa() { docker exec "$AUTHENTIK_DB_CONTAINER" psql -U authentik -d authentik -Atc "$1"; }

section "running Authentik containers"
docker ps --filter name=haven-authentik --format '{{.Names}}  {{.Image}}  {{.Status}}'
section "authentik_version_history, newest by timestamp"
q "SELECT id, timestamp, version, build FROM authentik_version_history ORDER BY timestamp DESC LIMIT 15"
section "authentik_version_history, newest by id (insert order)"
q "SELECT id, timestamp, version, build FROM authentik_version_history ORDER BY id DESC LIMIT 15"
section "rows per version"
q "SELECT version, count(*), min(timestamp), max(timestamp) FROM authentik_version_history GROUP BY version ORDER BY max(timestamp) DESC"
section "last Django migrations applied"
q "SELECT app, name, applied FROM django_migrations ORDER BY applied DESC LIMIT 15"
section "database time"
q "SELECT now(), current_setting('TimeZone')"

summary "authentik-server runs $(docker inspect -f '{{.Config.Image}}' "$AUTHENTIK_SERVER_CONTAINER" 2>/dev/null || echo '(not running)')"
summary "newest version history row: $(qa "SELECT version || ' at ' || timestamp FROM authentik_version_history ORDER BY timestamp DESC LIMIT 1")"
summary "last migration: $(qa "SELECT app || '.' || name || ' at ' || applied FROM django_migrations ORDER BY applied DESC LIMIT 1")"
