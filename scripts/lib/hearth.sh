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
AUTHENTIK_SERVER_CONTAINER="haven-authentik-server-1"
HEARTH_DUMP_DIR="var/backup/hearth"

# The nightly backup's log (cron and 25 backup append to it; common.sh).
BACKUP_LOG="$LOG_DIR/haven-backup.log"
# The monthly repository check's log (cron and 25 check-repo; common.sh).
CHECK_LOG="$LOG_DIR/haven-borg-check.log"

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

# authentik_db_wait [--fresh SINCE]: waits (3 minutes at most) until the
# Authentik Postgres accepts connections; with --fresh also until it logged,
# after SINCE, that it finished initialising a new data folder (during the
# first start a temporary server answers pg_isready before the real one).
authentik_db_wait() {
  local _ since=""
  [[ "${1:-}" == "--fresh" ]] && since="${2:?authentik_db_wait --fresh needs a time}"
  for _ in $(seq 1 60); do
    if docker exec "$AUTHENTIK_DB_CONTAINER" pg_isready -U authentik -d authentik >/dev/null 2>&1; then
      if [[ -z "$since" ]] ||
         docker logs --since "$since" "$AUTHENTIK_DB_CONTAINER" 2>&1 | grep -q 'PostgreSQL init process complete'; then
        return 0
      fi
    fi
    sleep "${HAVEN_WAIT_SECONDS:-3}"
  done
  die "the Authentik database did not become ready"
}

# ---------------------------------------------------------------------------
# Restore (after restore_dir and archive_contents; the target's services are
# stopped by the caller, which also starts them again)
# ---------------------------------------------------------------------------

VAULTWARDEN_DB_FILES=(db.sqlite3 db.sqlite3-wal db.sqlite3-shm)

# hearth_database_source TARGET: what the archive holds for a database:
#   dump  the nightly dump (archives from 2026-12-27 10:50 UTC on)
#   raw   the database files themselves (older archives)
#   none  neither (archives made as the haven user, see _update.md)
hearth_database_source() {
  local raw
  case "$1" in
    authentik) raw="$H/var/data/authentik/postgresql" ;;
    vaultwarden) raw="$H/var/data/vaultwarden/db.sqlite3" ;;
    *) die "'$1' is not a Hearth database" ;;
  esac
  if in_archive "$H/$(hearth_target_dump "$1")"; then echo dump
  elif in_archive "$raw"; then echo raw
  else echo none; fi
}

# hearth_restore_database TARGET: the archive's database in place of the
# live one (moved aside). Authentik: a dump is loaded into a new, empty
# Postgres, which this starts (authentik-db).
hearth_restore_database() {
  local target="$1" source live
  source="$(hearth_database_source "$target")"
  live="$(hearth_target_path "$target")"
  case "$target:$source" in
    *:none)
      warn "$target: the archive holds no database; the current one stays"
      summary "$target: not in the archive, current database kept"
      ;;
    authentik:dump) _authentik_load "$live" "$H/$(hearth_target_dump authentik)" ;;
    authentik:raw)
      extract "$live"
      set_aside "$live"
      put_in_place "$EXTRACT$live" "$live"
      summary "authentik: the archive's postgresql folder (raw files, archive from before 2026-12-27)"
      ;;
    vaultwarden:*) _vaultwarden_put "$source" "$live" "$H/$(hearth_target_dump vaultwarden)" ;;
  esac
}

_authentik_load() {
  local live="$1" dump="$2" since errors users
  extract "$dump"
  set_aside "$live"
  # A new, empty data folder: the postgres image initialises it and creates
  # the authentik role and database from the Compose environment.
  mkdir -p "$live"
  since="$(date --utc +%Y-%m-%dT%H:%M:%SZ)"
  log "authentik: starting an empty database"
  compose up -d authentik-db
  authentik_db_wait --fresh "$since"
  log "authentik: loading the dump ($(du -h "$EXTRACT$dump" | cut -f1))"
  # pg_dumpall recreates the role and the database, which the new container
  # already has: those two "already exists" errors are expected.
  docker exec -i "$AUTHENTIK_DB_CONTAINER" psql -U authentik -d postgres -q \
    < "$EXTRACT$dump" > "$WORK/authentik-load.log" 2>&1 || true
  errors="$(grep -c 'ERROR' "$WORK/authentik-load.log" || true)"
  grep 'ERROR' "$WORK/authentik-load.log" | head -n 20 || true
  [[ "$errors" == "2" ]] || warn "authentik: $errors ERROR lines while loading (2 expected); see $WORK/authentik-load.log"
  users="$(docker exec "$AUTHENTIK_DB_CONTAINER" psql -U authentik -d authentik -tAc \
    'select count(*) from authentik_core_user' 2>/dev/null || echo '?')"
  summary "authentik: dump loaded into an empty database, $errors ERROR lines (2 expected), $users users"
}

_vaultwarden_put() {
  local source="$1" live="$2" dump="$3" dir f files=() users items
  dir="$(dirname "$live")"
  if [[ "$source" == "dump" ]]; then
    extract "$dump"
  else
    for f in "${VAULTWARDEN_DB_FILES[@]}"; do
      in_archive "$dir/$f" && files+=("$dir/$f")
    done
    extract "${files[@]}"
  fi
  for f in "${VAULTWARDEN_DB_FILES[@]}"; do set_aside "$dir/$f"; done
  if [[ "$source" == "dump" ]]; then
    put_in_place "$EXTRACT$dump" "$live"
  else
    for f in "${files[@]}"; do put_in_place "$EXTRACT$f" "$f"; done
  fi
  users="$(sqlite3 "$live" 'select count(*) from users' 2>/dev/null || echo '?')"
  items="$(sqlite3 "$live" 'select count(*) from ciphers' 2>/dev/null || echo '?')"
  # After the counts: reading may create -wal/-shm files, owned by root.
  for f in "$dir"/db.sqlite3*; do
    chown --reference="$dir" "$f"
    chmod 0600 "$f"
  done
  summary "vaultwarden: the archive's $source copy of db.sqlite3, $users users, $items items"
}

# hearth_restore_volume TARGET: the archive's folder in place of the live one
# (moved aside). A volume never changes a database: vaultwarden-data keeps
# the live db.sqlite3 (copied into the restored folder; restore-database
# vaultwarden restores it).
hearth_restore_volume() {
  local target="$1" path f
  path="$(hearth_target_path "$target")"
  if ! in_archive "$path"; then
    warn "$target: not in the archive, left as is"
    summary "$target: not in the archive, left as is"
    return 0
  fi
  extract "$path"
  if [[ "$target" == "vaultwarden-data" ]]; then
    for f in "${VAULTWARDEN_DB_FILES[@]}"; do
      rm -f "$EXTRACT$path/$f"
      [[ -e "$path/$f" ]] && cp -a "$path/$f" "$EXTRACT$path/$f"
    done
  fi
  swap_in "$EXTRACT$path" "$path"
  summary "$target: folder restored"
}

# hearth_stop [SERVICE...]: stops the services (all of them without any),
# when the stack is configured at all. In a restore (after restore_dir) it
# records them in $WORK/stopped, for restore-rollback.
hearth_stop() {
  if [[ -n "${WORK:-}" && -d "$WORK" ]]; then
    echo "${*:-all}" >> "$WORK/stopped"
  fi
  if [[ ! -f "$H/etc/docker-compose.yml" ]]; then
    warn "no $H/etc/docker-compose.yml: nothing to stop"
    return 0
  fi
  log "stopping ${*:-the Hearth stack}"
  compose stop "$@"
}

# hearth_stopped DIR: prints the services the restore in DIR stopped, one
# line; "all" when it stopped the whole stack, or when DIR has no record
# (restores from before the record); nothing when it stopped none (ksuite).
hearth_stopped() {
  local file="$1/stopped"
  [[ -f "$file" ]] || { echo all; return 0; }
  if grep -qx all "$file"; then echo all; return 0; fi
  tr ' ' '\n' < "$file" | sed '/^$/d' | awk '!seen[$0]++' | tr '\n' ' ' | sed 's/ $//'
}

# hearth_start [SERVICE...]: starts the services (all without any) and shows
# the stack.
hearth_start() {
  log "starting ${*:-the Hearth stack}"
  compose up -d "$@"
  compose ps
}

# hearth_failed_hint: on a failed restore, says what to do.
hearth_failed_hint() {
  [[ "${HAVEN_RC:-0}" -eq 0 ]] && return 0
  echo "::error::the restore stopped halfway: services may be stopped and the moved-aside data is in ${WORK:-the restore folder}. Run restore-rollback to put it back."
}

# ---------------------------------------------------------------------------
# Restore test (24 restore-test, Plan B step 33): after restore_dir and
# archive_contents. Throwaway copies only: the live containers and files are
# read, never stopped or changed.
# ---------------------------------------------------------------------------

RT_AUTHENTIK_CONTAINER="haven-restore-test-authentik"

# hearth_test_files: the configuration and key files every Hearth archive
# needs for a rebuild.
hearth_test_files() {
  local path
  for path in "$H/etc/docker-compose.yml" "$H/etc/.env" "$H/var/data/authentik/media"; do
    if in_archive "$path"; then rt_ok "in the archive: ${path#"$H"/}"
    else rt_fail "not in $ARCHIVE: ${path#"$H"/}"; fi
  done
  if grep -qE "^${H#/}/var/data/vaultwarden/rsa_key" "$WORK/contents"; then
    rt_ok "in the archive: Vaultwarden's rsa_key"
  else
    rt_fail "not in $ARCHIVE: Vaultwarden's rsa_key (logins fail without it)"
  fi
  if in_archive "$H/var/backup/ksuite"; then rt_ok "in the archive: the kSuite mirror"
  else summary "not in the archive: the kSuite mirror (kSuite backup off)"; fi
}

# hearth_test_vaultwarden: the archive's Vaultwarden database, extracted to
# the restore folder (0700, removed on exit): integrity_check, users and
# items against the live database (read-only).
hearth_test_vaultwarden() {
  local source file live integrity users items live_users live_items
  source="$(hearth_database_source vaultwarden)"
  live="$(hearth_target_path vaultwarden)"
  case "$source" in
    dump) file="$H/$(hearth_target_dump vaultwarden)" ;;
    raw) file="$live" ;;
    *) rt_fail "vaultwarden: no database in $ARCHIVE"; return 0 ;;
  esac
  extract "$file"
  integrity="$(sqlite3 "$EXTRACT$file" 'PRAGMA integrity_check' 2>&1 | head -n 5 || true)"
  users="$(sqlite3 "$EXTRACT$file" 'select count(*) from users' 2>/dev/null || echo '?')"
  items="$(sqlite3 "$EXTRACT$file" 'select count(*) from ciphers' 2>/dev/null || echo '?')"
  live_users="$(sqlite3 -readonly "$live" 'select count(*) from users' 2>/dev/null || echo '?')"
  live_items="$(sqlite3 -readonly "$live" 'select count(*) from ciphers' 2>/dev/null || echo '?')"
  rm -f "$EXTRACT$file"
  if [[ "$integrity" != "ok" ]]; then
    rt_fail "vaultwarden: integrity_check says: $integrity"
  elif ! rt_count "$users" || ! rt_count "$items"; then
    rt_fail "vaultwarden: $users users, $items items in the restored copy"
  else
    rt_ok "vaultwarden ($source): integrity ok, $users users (live $live_users), $items items (live $live_items)"
  fi
}

# hearth_test_authentik: the archive's Authentik dump loaded into a
# throwaway Postgres (the live authentik-db's image, no network, no volume,
# removed on exit): the two expected ERROR lines, and the users against the
# live database.
hearth_test_authentik() {
  local dump image since errors users live_users _
  case "$(hearth_database_source authentik)" in
    dump) ;;
    raw) summary "authentik: $ARCHIVE holds the raw data folder (before 2026-12-27): not tested"; return 0 ;;
    *) rt_fail "authentik: no database in $ARCHIVE"; return 0 ;;
  esac
  dump="$H/$(hearth_target_dump authentik)"
  image="$(docker inspect --format '{{.Config.Image}}' "$AUTHENTIK_DB_CONTAINER")"
  docker rm -f "$RT_AUTHENTIK_CONTAINER" >/dev/null 2>&1 || true
  on_exit "docker rm -f $RT_AUTHENTIK_CONTAINER >/dev/null 2>&1"
  since="$(date --utc +%Y-%m-%dT%H:%M:%SZ)"
  log "authentik: a throwaway Postgres ($image)"
  docker run -d --rm --name "$RT_AUTHENTIK_CONTAINER" --network none \
    -e POSTGRES_USER=authentik -e POSTGRES_DB=authentik -e POSTGRES_HOST_AUTH_METHOD=trust \
    "$image" >/dev/null
  for _ in $(seq 1 60); do
    if docker logs --since "$since" "$RT_AUTHENTIK_CONTAINER" 2>&1 | grep -q 'PostgreSQL init process complete' &&
       docker exec "$RT_AUTHENTIK_CONTAINER" pg_isready -U authentik -d authentik >/dev/null 2>&1; then
      break
    fi
    sleep "${HAVEN_WAIT_SECONDS:-3}"
  done
  log "authentik: loading the dump, streamed from Borg"
  set +e
  borg_stream "$dump" |
    docker exec -i "$RT_AUTHENTIK_CONTAINER" psql -U authentik -d postgres -q > "$WORK/authentik-test.log" 2>&1
  local rc=("${PIPESTATUS[@]}")
  set -e
  errors="$(grep -c 'ERROR' "$WORK/authentik-test.log" || true)"
  users="$(docker exec "$RT_AUTHENTIK_CONTAINER" psql -U authentik -d authentik -tAc \
    'select count(*) from authentik_core_user' </dev/null 2>/dev/null || echo '?')"
  live_users="$(docker exec "$AUTHENTIK_DB_CONTAINER" psql -U authentik -d authentik -tAc \
    'select count(*) from authentik_core_user' </dev/null 2>/dev/null || echo '?')"
  docker rm -f "$RT_AUTHENTIK_CONTAINER" >/dev/null 2>&1 || true
  if [[ "${rc[0]}" -ne 0 ]]; then
    rt_fail "authentik: could not read the dump from $ARCHIVE (borg exit ${rc[0]})"
  elif [[ "$errors" != "2" ]]; then
    grep 'ERROR' "$WORK/authentik-test.log" | head -n 20 || true
    rt_fail "authentik: $errors ERROR lines while loading (2 expected)"
  elif ! rt_count "$users"; then
    rt_fail "authentik: $users users in the restored database"
  else
    rt_ok "authentik: dump loaded, 2 ERROR lines (expected), $users users (live $live_users)"
  fi
}
