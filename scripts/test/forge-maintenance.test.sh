# shellcheck shell=bash
# Tests for scripts/forge/maintenance/*. Run by scripts/test/run.sh. The
# shared parts (starters, refusals, failures) are in
# hearth-maintenance.test.sh; these check the Forge log and the WARNING
# count.

# A Forge with the installed backup.sh (a stand-in that logs as the real one
# does, one WARNING), root's 02:30 cron entry, a log with two runs and one
# archive.
_backup_forge() {
  local h="$HAVEN_ROOT"
  export HAVEN_ETC="$T/etc" HAVEN_LOG_DIR="$T/log" FAKE_CRONTABS="$T/crontabs"
  export FAKE_BORG_PASSPHRASE='pass phrase'
  mkdir -p "$HAVEN_ETC/cron.d" "$HAVEN_LOG_DIR" "$FAKE_CRONTABS" "$h/scripts"
  printf 'root:x:0:0::/root:/bin/bash\n' > "$HAVEN_ETC/passwd"
  printf '#Ansible: haven-borg-backup-forge\n30 2 * * * %s >> /var/log/haven-backup-forge.log 2>&1\n' \
    "$h/scripts/backup.sh" > "$FAKE_CRONTABS/root"
  live "$h/.borg_passphrase" "pass phrase"
  cat > "$h/scripts/backup.sh" <<'SCRIPT'
#!/usr/bin/env bash
export BORG_RSH="ssh -i /opt/haven/.ssh/borg_ed25519 -p 23"
export BORG_REPO="u1@box:./forge"
echo "[2026-12-28T20:00:00Z] haven-backup-forge — starting archive forge-2026-12-28T20:00"
echo "WARNING: failed to tar media/jellyfin-config (/x, tar exit 2)" >&2
echo "A /opt/haven/var/backup/forge/pvc/system_gatus.tar"
echo 'Creating archive at "u1@box.your-storagebox.de:./forge::forge-2026-12-28T20:00"'
echo "[2026-12-28T20:03:00Z] haven-backup-forge — completed successfully"
SCRIPT
  chmod +x "$h/scripts/backup.sh"
  cat > "$HAVEN_LOG_DIR/haven-backup-forge.log" <<'LOG'
[2026-12-28T01:30:02Z] haven-backup-forge — starting archive forge-2026-12-28T01:30
WARNING: pg_dumpall failed for documents/nextcloud-postgres
WARNING: hostPath /x for system/old does not exist, skipping
[2026-12-28T01:33:40Z] haven-backup-forge — completed successfully
[2026-12-28T09:28:02Z] haven-backup-forge — starting archive forge-2026-12-28T09:28
A /opt/haven/var/backup/forge/postgres/immich.sql
Creating archive at "u1@box.your-storagebox.de:./forge::forge-2026-12-28T09:28"
[2026-12-28T09:31:10Z] haven-backup-forge — completed successfully
LOG
  archive forge-2026-12-28T09:28 opt/haven/var/backup/forge/postgres/immich.sql "dump"
}

forge_maint_run() { remote forge "$SCRIPTS/forge/maintenance/$1.sh"; }

test_forge_backup_log() {
  _backup_forge
  forge_maint_run backup-log > "$T/out1" 2>&1
  assert_contains "$T/out1" "[summary] started by crontab root: 30 2 * * * $HAVEN_ROOT/scripts/backup.sh >> /var/log/haven-backup-forge.log 2>&1"
  assert_contains "$T/out1" "WARNING: pg_dumpall failed for documents/nextcloud-postgres"
  assert_contains "$T/out1" "[summary] last run: forge-2026-12-28T09:28 (started 2026-12-28T09:28:02Z), completed successfully"
  assert_not_contains "$T/out1" "WARNING lines"
  assert_not_contains "$T/out1" "A /opt/haven/var/backup"
  assert_not_contains "$T/out1" "your-storagebox.de"
  assert_contains "$T/out1" "[summary] newest archive: forge-2026-12-28T09:28 by root, 1 files"
  assert_contains "$T/calls" "borg info --last 20 u1@box:./forge"
  assert_not_contains "$T/out1" "pass phrase"
}

test_forge_backup_log_counts_warnings() {
  _backup_forge
  # The log ends with the night's run, which warned twice.
  head -n 4 "$HAVEN_LOG_DIR/haven-backup-forge.log" > "$T/log1"
  mv "$T/log1" "$HAVEN_LOG_DIR/haven-backup-forge.log"
  forge_maint_run backup-log > "$T/out1" 2>&1
  assert_contains "$T/out1" "[summary] last run: forge-2026-12-28T01:30 (started 2026-12-28T01:30:02Z), completed successfully, 2 WARNING lines: see the log"
}

test_forge_backup_runs_the_installed_script() {
  _backup_forge
  forge_maint_run backup > "$T/out1" 2>&1
  assert_contains "$HAVEN_LOG_DIR/haven-backup-forge.log" "starting archive forge-2026-12-28T20:00"
  assert_contains "$HAVEN_LOG_DIR/haven-backup-forge.log" "WARNING: failed to tar media/jellyfin-config"
  assert_contains "$HAVEN_LOG_DIR/haven-backup-forge.log" "A /opt/haven/var/backup/forge/pvc/system_gatus.tar"
  assert_contains "$T/out1" "WARNING: failed to tar media/jellyfin-config"
  assert_not_contains "$T/out1" "A /opt/haven/var/backup/forge/pvc/system_gatus.tar"
  assert_not_contains "$T/out1" "your-storagebox.de"
  assert_contains "$T/out1" "[summary] last run: forge-2026-12-28T09:28 (started 2026-12-28T09:28:02Z), completed successfully"
  assert_contains "$T/out1" "[summary] last run: forge-2026-12-28T20:00 (started 2026-12-28T20:00:00Z), completed successfully, 1 WARNING lines: see the log"
  assert_missing "$T/log/haven-backup.log"
}

# The installed borg-check.sh (a stand-in that logs as the real one does) and
# root's first-Sunday cron entry for it.
_check_forge() {
  _backup_forge
  local h="$HAVEN_ROOT" suffix=""
  [[ forge == forge ]] && suffix="-forge"
  printf '#Ansible: haven-borg-check%s\n0 4 1-7 * * %s --if-sunday >> /var/log/haven-borg-check%s.log 2>&1\n' \
    "$suffix" "$h/scripts/borg-check.sh" "$suffix" >> "$FAKE_CRONTABS/root"
  cat > "$h/scripts/borg-check.sh" <<'SCRIPT'
#!/usr/bin/env bash
echo "[2027-01-03T03:00:00Z] haven-borg-check — starting borg check of the forge repository"
if [[ -n "${FAKE_CHECK_FAIL:-}" ]]; then
  echo "Remote: u1@box.your-storagebox.de: segment 12 is damaged"
  echo "[2027-01-03T03:00:00Z] haven-borg-check — borg check failed (exit 1)"
  exit 1
fi
echo "terminating with success status, rc 0"
echo "[2027-01-03T03:00:00Z] haven-borg-check — borg check passed"
SCRIPT
  chmod +x "$h/scripts/borg-check.sh"
}

test_forge_check_repo_runs_the_installed_script() {
  _check_forge
  forge_maint_run check-repo > "$T/out1" 2>&1
  assert_contains "$T/out1" "[summary] repository check started by crontab root: 0 4 1-7 * * $HAVEN_ROOT/scripts/borg-check.sh --if-sunday"
  assert_not_contains "$T/out1" "[summary] repository check started by crontab root: #Ansible"
  # Before the run: no check yet; after it: passed, appended to the log.
  assert_contains "$T/out1" "[summary] no repository check in $HAVEN_LOG_DIR/haven-borg-check-forge.log"
  assert_contains "$HAVEN_LOG_DIR/haven-borg-check-forge.log" "starting borg check of the forge repository"
  assert_contains "$T/out1" "[summary] last repository check: started 2027-01-03T03:00:00Z, passed"
  # Not the nightly backup.
  assert_not_contains "$T/out1" "starting archive"
}

test_forge_check_repo_fails_when_the_check_fails() {
  _check_forge
  export FAKE_CHECK_FAIL=1
  assert_fails forge_maint_run check-repo
  assert_contains "$T/failed" "[summary] last repository check: started 2027-01-03T03:00:00Z, did not pass: see the log"
  assert_contains "$T/failed" "borg check failed (exit 1)"
  # The Storage Box's name stays in the server's log, not in the run's.
  assert_contains "$HAVEN_LOG_DIR/haven-borg-check-forge.log" "your-storagebox.de"
  assert_not_contains "$T/failed" "your-storagebox.de"
}

test_forge_check_repo_refuses_while_a_backup_runs() {
  _check_forge
  export FAKE_PGREP="1234 /bin/sh -c $HAVEN_ROOT/scripts/backup.sh"
  assert_fails forge_maint_run check-repo
  assert_contains "$T/failed" "a backup or a repository check is running already"
  assert_missing "$HAVEN_LOG_DIR/haven-borg-check-forge.log"
}

test_forge_check_repo_refuses_without_the_script() {
  _check_forge
  rm "$HAVEN_ROOT/scripts/borg-check.sh"
  assert_fails forge_maint_run check-repo
  assert_contains "$T/failed" "borg-check.sh is not installed"
}

test_forge_backup_log_shows_the_last_check() {
  _check_forge
  printf '[2027-01-03T03:00:00Z] haven-borg-check — starting borg check of the forge repository\n[2027-01-03T03:04:00Z] haven-borg-check — borg check passed\n' \
    > "$HAVEN_LOG_DIR/haven-borg-check-forge.log"
  forge_maint_run backup-log > "$T/out1" 2>&1
  assert_contains "$T/out1" "[summary] last repository check: started 2027-01-03T03:00:00Z, passed"
}
