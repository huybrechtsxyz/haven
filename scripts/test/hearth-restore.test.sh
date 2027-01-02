# shellcheck shell=bash
# Tests for scripts/hearth/restore/*. Run by scripts/test/run.sh.

# A live Hearth and two archives: hearth-2026-12-27T01:00 with dumps (the
# latest), hearth-2026-12-20T01:00 with raw database files.
_hearth() {
  local h="$HAVEN_ROOT" a="${HAVEN_ROOT#/}"
  live "$h/etc/docker-compose.yml" "live compose"
  live "$h/etc/.env" "live env"
  live "$h/var/data/authentik/postgresql/PG_VERSION" "live pg"
  live "$h/var/data/authentik/media/logo.png" "live logo"
  live "$h/var/data/vaultwarden/db.sqlite3" "live db"
  live "$h/var/data/vaultwarden/db.sqlite3-wal" "live wal"
  live "$h/var/data/vaultwarden/attachments/a1" "live attachment"
  live "$h/var/backup/ksuite/mail" "live mail"

  local d=hearth-2026-12-27T01:00
  archive "$d" "$a/etc/docker-compose.yml" "old compose"
  archive "$d" "$a/etc/.env" "old env"
  archive "$d" "$a/var/data/authentik/media/logo.png" "old logo"
  archive "$d" "$a/var/data/vaultwarden/attachments/a1" "old attachment"
  archive "$d" "$a/var/backup/ksuite/mail" "old mail"
  archive "$d" "$a/var/backup/hearth/authentik-postgres.sql" "old dump"
  archive "$d" "$a/var/backup/hearth/vaultwarden-db.sqlite3" "old db copy"

  local r=hearth-2026-12-20T01:00
  archive "$r" "$a/etc/.env" "raw env"
  archive "$r" "$a/var/data/authentik/postgresql/PG_VERSION" "raw pg"
  archive "$r" "$a/var/data/vaultwarden/db.sqlite3" "raw db"
  archive "$r" "$a/var/data/vaultwarden/attachments/a1" "raw attachment"

  export FAKE_BORG_LATEST="$d" FAKE_BORG_PASSPHRASE='pass phrase'
}

# hearth_run ACTION [TARGET] [ARCHIVE]: runs the script as the workflow does.
hearth_run() {
  BORG_PASSPHRASE='pass phrase' BORG_REPO=u1@box:./hearth \
    REMOTE_EXPORT="BORG_PASSPHRASE BORG_REPO" \
    remote hearth "$SCRIPTS/hearth/restore/$1.sh" "${2:--}" "${3:-latest}"
}

_work() { find "$HAVEN_ROOT/var/restore" -mindepth 1 -maxdepth 1 -type d | sort | tail -n 1; }

test_hearth_list_archives() {
  _hearth
  hearth_run list-archives > "$T/out1"
  assert_contains "$T/out1" "hearth-2026-12-20T01:00"
  assert_contains "$T/out1" "[summary] 2 archives, the latest hearth-2026-12-27T01:00"
  assert_contains "$T/out1" "[summary] no restore folders on Hearth"
  assert_not_contains "$T/out1" "pass phrase"
}

test_hearth_restore_database_vaultwarden() {
  _hearth
  hearth_run restore-database vaultwarden > "$T/out1"
  local h="$HAVEN_ROOT" w
  w="$(_work)"
  assert_content "$h/var/data/vaultwarden/db.sqlite3" "old db copy"
  assert_missing "$h/var/data/vaultwarden/db.sqlite3-wal"
  assert_content "$h/var/data/vaultwarden/attachments/a1" "live attachment"
  assert_content "$w/before$h/var/data/vaultwarden/db.sqlite3" "live db"
  assert_content "$w/before$h/var/data/vaultwarden/db.sqlite3-wal" "live wal"
  assert_missing "$w/archive"
  assert_contains "$TEST_LOG" "stop vaultwarden"
  assert_contains "$TEST_LOG" "up -d vaultwarden"
  assert_not_contains "$TEST_LOG" "authentik"
  assert_contains "$TEST_LOG" "sqlite3 $h/var/data/vaultwarden/db.sqlite3 select count(*) from users"
  assert_contains "$T/out1" "[summary] archive hearth-2026-12-27T01:00: database vaultwarden (dump)"
  assert_contains "$T/out1" "[summary] vaultwarden: the archive's dump copy of db.sqlite3, 3 users, 3 items"
}

test_hearth_restore_database_authentik_loads_the_dump() {
  _hearth
  export FAKE_PSQL_OUT=4
  hearth_run restore-database authentik hearth-2026-12-27T01:00 > "$T/out1"
  local h="$HAVEN_ROOT" w
  w="$(_work)"
  assert_dir "$h/var/data/authentik/postgresql"
  assert_missing "$h/var/data/authentik/postgresql/PG_VERSION"
  assert_content "$w/before$h/var/data/authentik/postgresql/PG_VERSION" "live pg"
  assert_content "$h/var/data/authentik/media/logo.png" "live logo"
  assert_contains "$TEST_LOG" "stop authentik-server authentik-worker authentik-db"
  assert_contains "$TEST_LOG" "up -d authentik-db"
  assert_contains "$TEST_LOG" "docker exec -i haven-authentik-db-1 psql -U authentik -d postgres -q"
  assert_contains "$TEST_LOG" "up -d authentik-server authentik-worker authentik-db"
  assert_contains "$T/out1" "users"
}

test_hearth_restore_database_raw_archive() {
  _hearth
  hearth_run restore-database authentik hearth-2026-12-20T01:00 > "$T/out1"
  assert_content "$HAVEN_ROOT/var/data/authentik/postgresql/PG_VERSION" "raw pg"
  assert_not_contains "$TEST_LOG" "psql"
  hearth_run restore-database vaultwarden hearth-2026-12-20T01:00 > "$T/out2"
  assert_content "$HAVEN_ROOT/var/data/vaultwarden/db.sqlite3" "raw db"
  assert_contains "$T/out2" "the archive's raw copy of db.sqlite3"
}

test_hearth_restore_database_refuses() {
  _hearth
  assert_fails hearth_run restore-database etc
  assert_contains "$T/failed" "etc is a volume: use restore-volume"
  assert_fails hearth_run restore-database
  assert_contains "$T/failed" "target is required"
  assert_fails hearth_run restore-database authentik forge-2026-12-27T01:30
  assert_contains "$T/failed" "does not start with hearth-"
  rm -rf "$FAKE_BORG_ARCHIVES/hearth-2026-12-27T01:00/${HAVEN_ROOT#/}/var/backup/hearth"
  assert_fails hearth_run restore-database vaultwarden
  assert_contains "$T/failed" "holds no vaultwarden database"
  assert_not_contains "$TEST_LOG" "docker"
  assert_content "$HAVEN_ROOT/var/data/vaultwarden/db.sqlite3" "live db"
  assert_eq "$(ls "$HAVEN_ROOT/var/restore")" "" "no restore folder left"
}

test_hearth_restore_volume_vaultwarden_keeps_the_database() {
  _hearth
  hearth_run restore-volume vaultwarden-data > "$T/out1"
  local h="$HAVEN_ROOT" w
  w="$(_work)"
  assert_content "$h/var/data/vaultwarden/attachments/a1" "old attachment"
  assert_content "$h/var/data/vaultwarden/db.sqlite3" "live db"
  assert_content "$h/var/data/vaultwarden/db.sqlite3-wal" "live wal"
  assert_content "$w/before$h/var/data/vaultwarden/attachments/a1" "live attachment"
  assert_content "$w/before$h/var/data/vaultwarden/db.sqlite3" "live db"
  assert_contains "$TEST_LOG" "stop vaultwarden"
  # A raw-era archive's db.sqlite3 does not replace the live one either.
  hearth_run restore-volume vaultwarden-data hearth-2026-12-20T01:00 > "$T/out2"
  assert_content "$h/var/data/vaultwarden/attachments/a1" "raw attachment"
  assert_content "$h/var/data/vaultwarden/db.sqlite3" "live db"
}

test_hearth_restore_volume_etc_and_ksuite() {
  _hearth
  hearth_run restore-volume etc > "$T/out1"
  assert_content "$HAVEN_ROOT/etc/.env" "old env"
  assert_contains "$TEST_LOG" ".env stop"
  assert_contains "$TEST_LOG" ".env up -d"
  : > "$TEST_LOG"
  hearth_run restore-volume ksuite > "$T/out2"
  assert_content "$HAVEN_ROOT/var/backup/ksuite/mail" "old mail"
  assert_not_contains "$TEST_LOG" "docker"
  assert_fails hearth_run restore-volume authentik
  assert_contains "$T/failed" "authentik is a database: use restore-database"
  rm -rf "$FAKE_BORG_ARCHIVES/hearth-2026-12-27T01:00/${HAVEN_ROOT#/}/var/data/authentik"
  assert_fails hearth_run restore-volume authentik-media
  assert_contains "$T/failed" "does not hold authentik-media"
}

test_hearth_restore_all_then_rollback_then_cleanup() {
  _hearth
  local h="$HAVEN_ROOT" w
  hearth_run restore-all > "$T/out1"
  w="$(_work)"
  assert_content "$h/etc/.env" "old env"
  assert_content "$h/var/data/authentik/media/logo.png" "old logo"
  assert_content "$h/var/data/vaultwarden/attachments/a1" "old attachment"
  assert_content "$h/var/data/vaultwarden/db.sqlite3" "old db copy"
  assert_missing "$h/var/data/vaultwarden/db.sqlite3-wal"
  assert_content "$h/var/backup/ksuite/mail" "old mail"
  assert_missing "$h/var/data/authentik/postgresql/PG_VERSION"
  assert_content "$w/before$h/var/data/vaultwarden/db.sqlite3" "live db"
  assert_content "$w/before$h/var/data/vaultwarden/db.sqlite3-wal" "live wal"

  hearth_run restore-rollback > "$T/out2"
  assert_content "$h/etc/.env" "live env"
  assert_content "$h/etc/docker-compose.yml" "live compose"
  assert_content "$h/var/data/authentik/postgresql/PG_VERSION" "live pg"
  assert_content "$h/var/data/authentik/media/logo.png" "live logo"
  assert_content "$h/var/data/vaultwarden/db.sqlite3" "live db"
  assert_content "$h/var/data/vaultwarden/db.sqlite3-wal" "live wal"
  assert_content "$h/var/data/vaultwarden/attachments/a1" "live attachment"
  assert_content "$h/var/backup/ksuite/mail" "live mail"
  assert_content "$w/after$h/etc/.env" "old env"
  assert_contains "$T/out2" "[summary] put back $h/etc"
  assert_fails hearth_run restore-rollback
  assert_contains "$T/failed" "no restore to roll back"

  hearth_run list-archives > "$T/out3"
  assert_contains "$T/out3" "rolled back"
  hearth_run restore-cleanup > "$T/out4"
  assert_contains "$T/out4" "[summary] removed $(basename "$w")"
  assert_eq "$(ls "$h/var/restore")" "" "restore folders removed"
  hearth_run restore-cleanup > "$T/out5"
  assert_contains "$T/out5" "nothing to remove"
}

test_hearth_restore_database_then_rollback() {
  _hearth
  hearth_run restore-database vaultwarden > "$T/out1"
  assert_content "$(_work)/stopped" "vaultwarden"
  : > "$TEST_LOG"
  hearth_run restore-rollback > "$T/out2"
  assert_content "$HAVEN_ROOT/var/data/vaultwarden/db.sqlite3" "live db"
  assert_content "$HAVEN_ROOT/var/data/vaultwarden/db.sqlite3-wal" "live wal"
  assert_missing "$HAVEN_ROOT/var/data/vaultwarden/db.sqlite3-shm"
  # Only what the restore stopped: Authentik keeps running.
  assert_contains "$TEST_LOG" ".env stop vaultwarden"
  assert_contains "$TEST_LOG" ".env up -d vaultwarden"
  assert_not_contains "$TEST_LOG" "authentik"
}

test_hearth_rollback_stops_what_the_restore_stopped() {
  _hearth
  hearth_run restore-volume ksuite > "$T/out1"
  : > "$TEST_LOG"
  hearth_run restore-rollback > "$T/out2"
  assert_content "$HAVEN_ROOT/var/backup/ksuite/mail" "live mail"
  assert_not_contains "$TEST_LOG" "docker"
  # A restore folder from before the record: the whole stack.
  hearth_run restore-volume authentik-media > "$T/out3"
  rm "$(_work)/stopped"
  : > "$TEST_LOG"
  hearth_run restore-rollback > "$T/out4"
  assert_contains "$TEST_LOG" ".env stop"
  assert_not_contains "$TEST_LOG" ".env stop authentik"
  load hearth
  assert_eq "$(hearth_stopped "$T")" all "no record"
  printf 'authentik-server authentik-worker\nvaultwarden\nvaultwarden\n' > "$T/stopped"
  assert_eq "$(hearth_stopped "$T")" "authentik-server authentik-worker vaultwarden"
  printf 'vaultwarden\nall\n' > "$T/stopped"
  assert_eq "$(hearth_stopped "$T")" all
}

# restore-test (Plan B step 33): the latest archive into throwaway copies.
_hearth_rt() {
  _hearth
  archive hearth-2026-12-27T01:00 "${HAVEN_ROOT#/}/var/data/vaultwarden/rsa_key.pem" "old key"
  export FAKE_PSQL_IN="$T/psql-in" FAKE_PSQL_COUNT=4 \
    FAKE_PSQL_OUT=$'ERROR:  role "authentik" already exists\nERROR:  database "authentik" already exists'
}

_hearth_nothing_live_changed() {
  local h="$HAVEN_ROOT"
  assert_content "$h/var/data/vaultwarden/db.sqlite3" "live db"
  assert_content "$h/var/data/authentik/postgresql/PG_VERSION" "live pg"
  assert_content "$h/etc/.env" "live env"
  assert_not_contains "$TEST_LOG" "docker compose"
  assert_not_contains "$TEST_LOG" " stop "
  # The restore folder is gone (nothing was moved aside).
  [[ -z "$(find "$h/var/restore" -mindepth 1 2>/dev/null)" ]] || fail "restore folder left behind: $(find "$h/var/restore" -mindepth 1)"
}

test_hearth_restore_test_passes() {
  _hearth_rt
  hearth_run restore-test > "$T/out1"
  assert_contains "$T/out1" "[summary] restore test of hearth-2026-12-27T01:00 into throwaway copies"
  assert_contains "$T/out1" "[summary] ok: in the archive: etc/docker-compose.yml"
  assert_contains "$T/out1" "[summary] ok: in the archive: Vaultwarden's rsa_key"
  assert_contains "$T/out1" "[summary] ok: vaultwarden (dump): integrity ok, 3 users (live 3), 3 items (live 3)"
  assert_contains "$T/out1" "[summary] ok: authentik: dump loaded, 2 ERROR lines (expected), 4 users (live 4)"
  assert_contains "$T/out1" "[summary] restore test of hearth-2026-12-27T01:00 passed; nothing live was changed"
  # The dump went from Borg straight into the throwaway container.
  assert_content "$T/psql-in" "old dump"
  assert_contains "$TEST_LOG" "borg extract --stdout u1@box:./hearth::hearth-2026-12-27T01:00 ${HAVEN_ROOT#/}/var/backup/hearth/authentik-postgres.sql"
  assert_contains "$TEST_LOG" "docker run -d --rm --name haven-restore-test-authentik --network none"
  assert_contains "$TEST_LOG" "docker exec -i haven-restore-test-authentik psql -U authentik -d postgres -q"
  assert_contains "$TEST_LOG" "sqlite3 -readonly $HAVEN_ROOT/var/data/vaultwarden/db.sqlite3 select count(*) from users"
  # Removed afterwards, and again on exit.
  [[ "$(grep -c 'docker rm -f haven-restore-test-authentik' "$TEST_LOG")" -ge 3 ]] || fail "the throwaway container is not removed"
  _hearth_nothing_live_changed
  assert_not_contains "$T/out1" "pass phrase"
}

test_hearth_restore_test_fails_on_a_damaged_copy() {
  _hearth_rt
  export FAKE_SQLITE_INTEGRITY="*** in database main ***"
  assert_fails hearth_run restore-test
  assert_contains "$T/failed" "[summary] FAILED: vaultwarden: integrity_check says: *** in database main ***"
  assert_contains "$T/failed" "1 restore test check(s) failed"
  assert_contains "$TEST_LOG" "docker rm -f haven-restore-test-authentik"
  _hearth_nothing_live_changed
}

test_hearth_restore_test_fails_on_an_empty_or_unexpected_load() {
  _hearth_rt
  export FAKE_PSQL_COUNT=0 FAKE_PSQL_OUT="ERROR:  syntax error"
  rm "$FAKE_BORG_ARCHIVES/hearth-2026-12-27T01:00/${HAVEN_ROOT#/}/etc/.env"
  assert_fails hearth_run restore-test
  assert_contains "$T/failed" "[summary] FAILED: authentik: 1 ERROR lines while loading (2 expected)"
  assert_contains "$T/failed" "[summary] FAILED: not in hearth-2026-12-27T01:00: etc/.env"
  assert_contains "$T/failed" "2 restore test check(s) failed"
  _hearth_nothing_live_changed
}
