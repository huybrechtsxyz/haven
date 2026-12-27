#!/usr/bin/env bash
# =============================================================================
# Restore Hearth from a Borg archive. Run on Hearth as root by
# "24 - Hearth - Restore" (.github/workflows/restore-hearth.yml), which sends
# this script over SSH stdin with BORG_PASSPHRASE and BORG_REPO set first, so
# the passphrase never appears on a command line.
#
#   hearth-restore.sh <archive|latest> <restart: true|false>
#
# What it does:
#   1. Extracts the archive into /opt/haven/var/restore/<time>/archive (0700),
#      never straight over the live files.
#   2. Stops the Hearth stack (Compose project "haven").
#   3. For each folder the archive holds (etc, var/data/authentik,
#      var/data/vaultwarden, var/backup/ksuite): moves the live folder to
#      /opt/haven/var/restore/<time>/before/ and puts the archived one in its
#      place. Files that are not in the archive do not survive, so the
#      result is the archive's state, not a mix. The "before" copy is kept
#      for a rollback; delete it once the restore is checked.
#   4. Databases:
#      - Archives from 2026-12-27 10:50 UTC on hold dumps in var/backup/hearth/:
#        Authentik's pg_dumpall is loaded into a new, empty Postgres
#        (started alone), and Vaultwarden's sqlite3 copy becomes db.sqlite3.
#      - Older archives hold the raw postgresql/ folder and db.sqlite3*:
#        those come back with their folders in step 3.
#      - An archive with neither (made as the haven user, see _update.md)
#        keeps the current database, with a WARNING.
#   5. Starts the stack again when <restart> is true.
# The extracted copy (plaintext dumps) is removed on exit.
# =============================================================================
set -euo pipefail

ARCHIVE_ARG="${1:?archive name or latest}"
RESTART="${2:-true}"
H="${HAVEN_ROOT:-/opt/haven}"
DB_CONTAINER="haven-authentik-db-1"

: "${BORG_PASSPHRASE:?BORG_PASSPHRASE not set}"
: "${BORG_REPO:?BORG_REPO not set}"
export BORG_PASSPHRASE BORG_REPO
export BORG_RSH="${BORG_RSH:-ssh -i $H/.ssh/borg_ed25519 -p 23 -o StrictHostKeyChecking=yes}"

log() { echo "[$(date --utc +%Y-%m-%dT%H:%M:%SZ)] haven-restore — $*"; }
compose() {
  docker compose --project-name haven -f "$H/etc/docker-compose.yml" \
    --env-file "$H/etc/.env" "$@"
}

if [[ "$ARCHIVE_ARG" == "latest" ]]; then
  ARCHIVE="$(borg list --short --glob-archives 'hearth-*' --last 1 "$BORG_REPO")"
  [[ -n "$ARCHIVE" ]] || { echo "::error::no hearth-* archive in the repository" >&2; exit 1; }
else
  ARCHIVE="$ARCHIVE_ARG"
fi

WORK="$H/var/restore/$(date --utc +%Y%m%dT%H%M%SZ)"
EXTRACT="$WORK/archive"
BEFORE="$WORK/before"
mkdir -p "$EXTRACT" "$BEFORE"
chmod 0700 "$H/var/restore" "$WORK"
trap 'rm -rf "${EXTRACT:?}"' EXIT

log "restoring archive $ARCHIVE"
log "extracting into $EXTRACT"
(cd "$EXTRACT" && borg extract "$BORG_REPO::$ARCHIVE")
X="$EXTRACT/${H#/}"
[[ -d "$X" ]] || { echo "::error::the archive holds nothing under $H" >&2; exit 1; }
echo "=== archive contents (top level)"
ls -la "$X" "$X/var" "$X/var/data" 2>/dev/null || true

DUMP_PG="$X/var/backup/hearth/authentik-postgres.sql"
DUMP_VW="$X/var/backup/hearth/vaultwarden-db.sqlite3"
if [[ -f "$DUMP_PG" ]]; then PG_MODE=dump
elif [[ -d "$X/var/data/authentik/postgresql" ]]; then PG_MODE=raw
else PG_MODE=none; fi
if [[ -f "$DUMP_VW" ]]; then VW_MODE=dump
elif [[ -f "$X/var/data/vaultwarden/db.sqlite3" ]]; then VW_MODE=raw
else VW_MODE=none; fi
log "authentik database: $PG_MODE; vaultwarden database: $VW_MODE"

log "stopping the Hearth stack"
if [[ -f "$H/etc/docker-compose.yml" ]]; then
  compose stop
else
  echo "WARNING: no $H/etc/docker-compose.yml: nothing to stop" >&2
fi

# Live folder aside, archived folder in its place.
for rel in etc var/data/authentik var/data/vaultwarden var/backup/ksuite; do
  [[ -e "$X/$rel" ]] || { log "not in the archive, left as is: $rel"; continue; }
  if [[ -e "$H/$rel" ]]; then
    mkdir -p "$BEFORE/$(dirname "$rel")"
    mv "$H/$rel" "$BEFORE/$rel"
  fi
  mkdir -p "$H/$(dirname "$rel")"
  mv "$X/$rel" "$H/$rel"
  log "restored $rel (previous copy in $BEFORE/$rel)"
done

# Authentik database.
case "$PG_MODE" in
  raw) log "authentik: the archive's raw postgresql/ folder is back in place" ;;
  none)
    echo "WARNING: the archive has no Authentik database; keeping the current one" >&2
    if [[ -d "$BEFORE/var/data/authentik/postgresql" ]]; then
      mv "$BEFORE/var/data/authentik/postgresql" "$H/var/data/authentik/postgresql"
    fi
    ;;
  dump)
    # A new, empty data folder: the postgres image initialises it and
    # creates the authentik role and database from the Compose environment.
    mkdir -p "$H/var/data/authentik/postgresql"
    log "authentik: starting an empty database"
    compose up -d authentik-db
    for _ in $(seq 1 60); do
      if docker logs "$DB_CONTAINER" 2>&1 | grep -q 'PostgreSQL init process complete' &&
         docker exec "$DB_CONTAINER" pg_isready -U authentik -d authentik >/dev/null 2>&1; then
        break
      fi
      sleep 3
    done
    docker exec "$DB_CONTAINER" pg_isready -U authentik -d authentik
    log "authentik: loading the dump ($(du -h "$DUMP_PG" | cut -f1))"
    # pg_dumpall recreates the role and the database, which the new
    # container already has: those two "already exists" errors are expected.
    docker exec -i "$DB_CONTAINER" psql -U authentik -d postgres -q \
      < "$DUMP_PG" > "$WORK/authentik-load.log" 2>&1 || true
    ERRORS="$(grep -c 'ERROR' "$WORK/authentik-load.log" || true)"
    log "authentik: load finished with $ERRORS ERROR line(s) (2 expected: role and database exist)"
    grep 'ERROR' "$WORK/authentik-load.log" | head -n 20 || true
    USERS="$(docker exec "$DB_CONTAINER" psql -U authentik -d authentik -tAc \
      'select count(*) from authentik_core_user' 2>&1 || true)"
    log "authentik: users in the restored database: $USERS"
    ;;
esac

# Vaultwarden database.
VW="$H/var/data/vaultwarden"
case "$VW_MODE" in
  raw) log "vaultwarden: the archive's raw db.sqlite3 is back in place" ;;
  none)
    echo "WARNING: the archive has no Vaultwarden database; keeping the current one" >&2
    for f in "$BEFORE"/var/data/vaultwarden/db.sqlite3*; do
      [[ -e "$f" ]] && mv "$f" "$VW/"
    done
    ;;
  dump)
    rm -f "$VW/db.sqlite3" "$VW/db.sqlite3-wal" "$VW/db.sqlite3-shm"
    cp "$DUMP_VW" "$VW/db.sqlite3"
    chown --reference="$VW" "$VW/db.sqlite3"
    chmod 0600 "$VW/db.sqlite3"
    log "vaultwarden: db.sqlite3 restored from the archive's copy"
    ;;
esac

if [[ "$RESTART" == "true" ]]; then
  log "starting the Hearth stack"
  compose up -d
  compose ps
else
  log "restart_services is false: the stack stays stopped (authentik-db may be running)"
fi

log "done. The previous state is in $BEFORE; delete it once the restore is checked"
