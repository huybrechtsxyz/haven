# shellcheck shell=bash
# Tests for scripts/hearth/maintenance/*. Run by scripts/test/run.sh.

# A Hearth with the installed backup.sh (a stand-in that logs as the real one
# does), root's cron entry, a log with three runs and two archives.
_backup_hearth() {
  local h="$HAVEN_ROOT"
  export HAVEN_ETC="$T/etc" HAVEN_LOG_DIR="$T/log" FAKE_CRONTABS="$T/crontabs"
  export FAKE_BORG_PASSPHRASE='pass phrase'
  mkdir -p "$HAVEN_ETC/cron.d" "$HAVEN_LOG_DIR" "$FAKE_CRONTABS" "$h/scripts"
  printf 'root:x:0:0::/root:/bin/bash\nhaven:x:1000:1000::/home/haven:/bin/bash\n' > "$HAVEN_ETC/passwd"
  printf '#Ansible: haven-backup\n0 2 * * * %s >> /var/log/haven-backup.log 2>&1\n' \
    "$h/scripts/backup.sh" > "$FAKE_CRONTABS/root"
  live "$h/.borg_passphrase" "pass phrase"
  cat > "$h/scripts/backup.sh" <<'SCRIPT'
#!/usr/bin/env bash
export BORG_RSH="ssh -i /opt/haven/.ssh/borg_ed25519 -p 23"
export BORG_REPO="u1@box:./hearth"
echo "[2026-12-28T10:00:00Z] haven-backup — starting archive hearth-2026-12-28T10:00"
echo "A /opt/haven/etc/new-file"
echo 'Creating archive at "u1@box.your-storagebox.de:./hearth::hearth-2026-12-28T10:00"'
echo "Repository: ssh://u1@box.your-storagebox.de/./hearth"
echo "Number of files: 212"
[[ -z "${FAKE_BACKUP_FAIL:-}" ]] || { echo "borg create failed" >&2; exit 2; }
echo "[2026-12-28T10:00:09Z] haven-backup — completed successfully"
SCRIPT
  chmod +x "$h/scripts/backup.sh"
  cat > "$HAVEN_LOG_DIR/haven-backup.log" <<'LOG'
[2026-12-26T01:00:02Z] haven-backup — starting archive hearth-2026-12-26T01:00
[2026-12-26T01:00:40Z] haven-backup — completed successfully
[2026-12-27T01:00:02Z] haven-backup — starting archive hearth-2026-12-27T01:00
A /opt/haven/etc/.env
[2026-12-27T01:00:40Z] haven-backup — completed successfully
[2026-12-28T01:00:02Z] haven-backup — starting archive hearth-2026-12-28T01:00
Reading cached archive chunk index for hearth-2026-12-27T01:00
Creating archive at "u1@box.your-storagebox.de:./hearth::hearth-2026-12-28T01:00"
Repository: ssh://u1@box.your-storagebox.de/./hearth
Number of files: 211
M /opt/haven/var/data/vaultwarden/db.sqlite3
[2026-12-28T01:00:41Z] haven-backup — completed successfully
LOG
  archive hearth-2026-12-27T01:00 opt/haven/etc/.env "env"
  archive hearth-2026-12-28T01:00 opt/haven/etc/.env "env"
  archive hearth-2026-12-28T01:00 opt/haven/etc/docker-compose.yml "compose"
}

maint_run() { remote hearth "$SCRIPTS/hearth/maintenance/$1.sh"; }

test_hearth_backup_log() {
  _backup_hearth
  maint_run backup-log > "$T/out1" 2>&1
  assert_contains "$T/out1" "[summary] started by crontab root: 0 2 * * * $HAVEN_ROOT/scripts/backup.sh"
  assert_not_contains "$T/out1" "[summary] started by crontab root: #Ansible"
  assert_contains "$T/out1" "crontab root: #Ansible: haven-backup"
  assert_not_contains "$T/out1" "nothing starts backup.sh"
  # The last two runs, without borg's file list.
  assert_contains "$T/out1" "starting archive hearth-2026-12-27T01:00"
  assert_not_contains "$T/out1" "starting archive hearth-2026-12-26T01:00"
  assert_not_contains "$T/out1" "A /opt/haven/etc/.env"
  assert_not_contains "$T/out1" "M /opt/haven/var/data"
  assert_not_contains "$T/out1" "Reading cached archive chunk index"
  assert_not_contains "$T/out1" "your-storagebox.de"
  assert_contains "$T/out1" "Number of files: 211"
  assert_contains "$T/out1" "[summary] last run: hearth-2026-12-28T01:00 (started 2026-12-28T01:00:02Z), completed successfully"
  assert_contains "$T/out1" "[summary] newest archive: hearth-2026-12-28T01:00 by root, 2 files"
  assert_contains "$T/out1" "[summary] last 2 archives by user: root 2"
  assert_contains "$T/calls" "borg info --last 20 u1@box:./hearth"
  # Report only: the backup did not run, the passphrase is not shown.
  assert_not_contains "$HAVEN_LOG_DIR/haven-backup.log" "hearth-2026-12-28T10:00"
  assert_not_contains "$T/out1" "pass phrase"
}

test_hearth_backup_log_unfinished_run_and_no_cron() {
  _backup_hearth
  rm "$FAKE_CRONTABS/root"
  # Ubuntu's own timer does not count as a starter.
  printf 'Tue 2026-12-29 00:00 4h - - dpkg-db-backup.timer dpkg-db-backup.service\n' > "$T/timers"
  export FAKE_TIMERS="$T/timers"
  printf '[2026-12-28T12:00:02Z] haven-backup — starting archive hearth-2026-12-28T12:00\n' \
    >> "$HAVEN_LOG_DIR/haven-backup.log"
  maint_run backup-log > "$T/out1" 2>&1
  assert_contains "$T/out1" "[summary] nothing starts backup.sh"
  assert_contains "$T/out1" "[summary] last run: hearth-2026-12-28T12:00 (started 2026-12-28T12:00:02Z), did not complete: see the log"
}

test_hearth_backup_log_other_starters() {
  _backup_hearth
  printf '0 2 * * * %s\n' "$HAVEN_ROOT/scripts/backup.sh" > "$FAKE_CRONTABS/haven"
  printf '# backup comment\n30 3 * * * root /usr/local/bin/backup.sh\n' > "$HAVEN_ETC/cron.d/extra"
  printf 'Mon 2026-12-29 03:00 15h - - haven-backup.timer haven-backup.service\n' > "$T/timers"
  printf 'Tue 2026-12-29 00:00 4h - - dpkg-db-backup.timer dpkg-db-backup.service\n' >> "$T/timers"
  export FAKE_TIMERS="$T/timers" FAKE_BORG_USER=haven
  maint_run backup-log > "$T/out1" 2>&1
  assert_contains "$T/out1" "[summary] started by crontab haven: 0 2 * * *"
  assert_contains "$T/out1" "[summary] started by $HAVEN_ETC/cron.d/extra: 30 3 * * * root /usr/local/bin/backup.sh"
  assert_not_contains "$T/out1" "[summary] started by $HAVEN_ETC/cron.d/extra: # backup comment"
  assert_contains "$T/out1" "[summary] started by systemd timer: Mon 2026-12-29 03:00"
  assert_contains "$T/out1" "dpkg-db-backup.timer"
  assert_not_contains "$T/out1" "[summary] started by systemd timer: Tue 2026-12-29 00:00"
  assert_contains "$T/out1" "[summary] last 2 archives by user: haven 2"
}

test_hearth_backup_runs_the_installed_script() {
  _backup_hearth
  maint_run backup > "$T/out1" 2>&1
  # As cron: the whole output, file list included, appended to the log;
  # the run's output without the file list and the Storage Box address.
  assert_contains "$HAVEN_LOG_DIR/haven-backup.log" "starting archive hearth-2026-12-28T10:00"
  assert_contains "$HAVEN_LOG_DIR/haven-backup.log" "A /opt/haven/etc/new-file"
  assert_contains "$HAVEN_LOG_DIR/haven-backup.log" "Repository: ssh://u1@box.your-storagebox.de/./hearth"
  assert_contains "$T/out1" "Number of files: 212"
  assert_not_contains "$T/out1" "A /opt/haven/etc/new-file"
  assert_not_contains "$T/out1" "your-storagebox.de"
  assert_contains "$HAVEN_LOG_DIR/haven-backup.log" "starting archive hearth-2026-12-26T01:00"
  # The report first, then the run.
  assert_contains "$T/out1" "[summary] last run: hearth-2026-12-28T01:00 (started 2026-12-28T01:00:02Z), completed successfully"
  assert_contains "$T/out1" "[summary] last run: hearth-2026-12-28T10:00 (started 2026-12-28T10:00:00Z), completed successfully"
  assert_not_contains "$T/out1" "pass phrase"
}

test_hearth_backup_failure_fails_the_run() {
  _backup_hearth
  export FAKE_BACKUP_FAIL=1
  assert_fails maint_run backup
  assert_contains "$T/failed" "borg create failed"
  assert_contains "$T/failed" "[summary] last run: hearth-2026-12-28T10:00 (started 2026-12-28T10:00:00Z), did not complete: see the log"
  assert_contains "$T/failed" "backup.sh failed (exit 2)"
  assert_contains "$HAVEN_LOG_DIR/haven-backup.log" "borg create failed"
}

test_hearth_backup_refusals() {
  _backup_hearth
  export FAKE_PGREP="1234 /bin/sh -c $HAVEN_ROOT/scripts/backup.sh"
  assert_fails maint_run backup
  assert_contains "$T/failed" "a backup is running already"
  assert_not_contains "$HAVEN_LOG_DIR/haven-backup.log" "hearth-2026-12-28T10:00"

  unset FAKE_PGREP
  rm "$HAVEN_ROOT/scripts/backup.sh"
  assert_fails maint_run backup
  assert_contains "$T/failed" "scripts/backup.sh is not installed"
  assert_contains "$T/failed" "[summary] borg info skipped: no backup.sh or passphrase file installed"
}
