# shellcheck shell=bash disable=SC2034 # variables for the scripts that source this file
# =============================================================================
# Hearth helpers (Docker Compose project "haven"). Loaded after common.sh by
# scripts/run-remote.sh; see common.sh.
#
# Restore targets, the names the x4 restore workflow offers:
#
#   database  authentik      Postgres, dumped nightly to
#                            var/backup/hearth/authentik-postgres.sql
#             vaultwarden    SQLite, copied nightly to
#                            var/backup/hearth/vaultwarden-db.sqlite3
#   volume    etc            the whole Compose configuration (all services)
#             authentik-media
#             vaultwarden-data   attachments, sends, keys (db.sqlite3 is the
#                            vaultwarden database target)
#             ksuite         the kSuite mail and calendar mirror (no service)
# =============================================================================

HEARTH_PROJECT="haven"
AUTHENTIK_DB_CONTAINER="haven-authentik-db-1"
HEARTH_DUMP_DIR="var/backup/hearth"

HEARTH_DATABASES=(authentik vaultwarden)
HEARTH_VOLUMES=(etc authentik-media vaultwarden-data ksuite)

compose() {
  docker compose --project-name "$HEARTH_PROJECT" -f "$H/etc/docker-compose.yml" \
    --env-file "$H/etc/.env" "$@"
}

# hearth_target_kind TARGET: prints database or volume; dies for an unknown
# target.
hearth_target_kind() {
  case "$1" in
    authentik|vaultwarden) echo database ;;
    etc|authentik-media|vaultwarden-data|ksuite) echo volume ;;
    *) die "unknown Hearth target '$1' (databases: ${HEARTH_DATABASES[*]}; volumes: ${HEARTH_VOLUMES[*]})" ;;
  esac
}

# hearth_target_path TARGET: the target's live data (absolute).
hearth_target_path() {
  case "$1" in
    authentik) echo "$H/var/data/authentik/postgresql" ;;
    vaultwarden) echo "$H/var/data/vaultwarden/db.sqlite3" ;;
    etc) echo "$H/etc" ;;
    authentik-media) echo "$H/var/data/authentik/media" ;;
    vaultwarden-data) echo "$H/var/data/vaultwarden" ;;
    ksuite) echo "$H/var/backup/ksuite" ;;
    *) hearth_target_kind "$1" >/dev/null ;;
  esac
}

# hearth_target_dump TARGET: a database's nightly dump, relative to $H.
hearth_target_dump() {
  case "$1" in
    authentik) echo "$HEARTH_DUMP_DIR/authentik-postgres.sql" ;;
    vaultwarden) echo "$HEARTH_DUMP_DIR/vaultwarden-db.sqlite3" ;;
    *) die "'$1' is not a Hearth database" ;;
  esac
}

# hearth_target_services TARGET: the Compose services that use the target
# (to stop before it changes, and start after). "etc" is all of them;
# "ksuite" none.
hearth_target_services() {
  case "$1" in
    authentik) echo authentik-server authentik-worker authentik-db ;;
    authentik-media) echo authentik-server authentik-worker ;;
    vaultwarden|vaultwarden-data) echo vaultwarden ;;
    etc) compose config --services | tr '\n' ' ' ;;
    ksuite) echo ;;
    *) hearth_target_kind "$1" >/dev/null ;;
  esac
}

# authentik_db_wait: waits (3 minutes at most) until the Authentik Postgres
# has finished its first start and accepts connections.
authentik_db_wait() {
  local _
  for _ in $(seq 1 60); do
    if docker exec "$AUTHENTIK_DB_CONTAINER" pg_isready -U authentik -d authentik >/dev/null 2>&1; then
      if [[ "${1:-}" != "--fresh" ]] ||
         docker logs "$AUTHENTIK_DB_CONTAINER" 2>&1 | grep -q 'PostgreSQL init process complete'; then
        return 0
      fi
    fi
    sleep "${HAVEN_WAIT_SECONDS:-3}"
  done
  die "the Authentik database did not become ready"
}
