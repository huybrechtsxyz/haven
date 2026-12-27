# shellcheck shell=bash disable=SC2034 # read by the lib functions under test
# Tests for scripts/lib/common.sh. Run by scripts/test/run.sh.

test_common_borg_env_needs_passphrase_and_repo() {
  load hearth
  unset BORG_PASSPHRASE BORG_REPO
  assert_fails borg_env
  assert_contains "$T/failed" "BORG_PASSPHRASE is not set"
  BORG_PASSPHRASE=secret
  assert_fails borg_env
  assert_contains "$T/failed" "BORG_REPO is not set"
  BORG_REPO=user@host:./hearth
  unset BORG_RSH
  borg_env
  assert_eq "$BORG_RSH" "ssh -i $HAVEN_ROOT/.ssh/borg_ed25519 -p 23 -o StrictHostKeyChecking=yes"
}

test_common_borg_archive() {
  load hearth
  BORG_PASSPHRASE=secret BORG_REPO=user@host:./hearth
  borg_env
  export FAKE_BORG_LATEST=hearth-2026-12-27T01:00
  assert_eq "$(borg_archive latest hearth)" hearth-2026-12-27T01:00
  assert_eq "$(borg_archive "" hearth)" hearth-2026-12-27T01:00
  assert_contains "$TEST_LOG" "borg list --short --glob-archives hearth-* --last 1 user@host:./hearth"
  assert_eq "$(borg_archive hearth-2026-12-01T01:00 hearth)" hearth-2026-12-01T01:00
  assert_fails borg_archive forge-2026-12-01T01:30 hearth
  assert_contains "$T/failed" "does not start with hearth-"
  export FAKE_BORG_LATEST=""
  assert_fails borg_archive latest hearth
  assert_contains "$T/failed" "no hearth-* archive"
}

test_common_borg_extract() {
  load hearth
  BORG_PASSPHRASE=secret BORG_REPO=repo
  borg_env
  archive hearth-1 opt/haven/etc/.env "A=1"
  archive hearth-1 opt/haven/var/x "x"
  borg_extract hearth-1 "$T/out1" opt/haven/etc
  assert_content "$T/out1/opt/haven/etc/.env" "A=1"
  assert_missing "$T/out1/opt/haven/var"
}

test_common_restore_dir_is_private_and_extract_goes() {
  load hearth
  live "$HAVEN_ROOT/etc/.env" "env"
  (
    restore_dir
    echo "$WORK" > "$T/work"
    echo dump > "$EXTRACT/dump.sql"
    move_aside "$HAVEN_ROOT/etc"
  )
  WORK="$(cat "$T/work")"
  assert_dir "$WORK/before"
  assert_missing "$WORK/archive"
  assert_mode "$HAVEN_ROOT/var/restore" 700
  assert_mode "$WORK" 700
}

test_common_restore_dir_goes_when_nothing_moved() {
  load hearth
  ( restore_dir; echo "$WORK" > "$T/work" )
  assert_missing "$(cat "$T/work")"
}

test_common_set_aside_deletes_copies_under_a_moved_folder() {
  load hearth
  live "$HAVEN_ROOT/data/vw/db" "live db"
  live "$HAVEN_ROOT/data/other" "other"
  restore_dir
  live "$T/new/vw/db" "copy of live db"
  swap_in "$T/new/vw" "$HAVEN_ROOT/data/vw"
  set_aside "$HAVEN_ROOT/data/vw/db"
  assert_missing "$HAVEN_ROOT/data/vw/db"
  assert_content "$BEFORE$HAVEN_ROOT/data/vw/db" "live db"
  set_aside "$HAVEN_ROOT/data/other"
  assert_content "$BEFORE$HAVEN_ROOT/data/other" "other"
  assert_content "$WORK/moved" "$HAVEN_ROOT/data/vw
$HAVEN_ROOT/data/other"
}

test_common_swap_and_rollback() {
  load hearth
  live "$HAVEN_ROOT/etc/.env" "old env"
  live "$HAVEN_ROOT/var/data/vaultwarden/db.sqlite3" "old db"
  restore_dir
  live "$T/new/etc/.env" "new env"
  live "$T/new/db.sqlite3" "new db"
  swap_in "$T/new/etc" "$HAVEN_ROOT/etc"
  swap_in "$T/new/db.sqlite3" "$HAVEN_ROOT/var/data/vaultwarden/db.sqlite3"
  assert_content "$HAVEN_ROOT/etc/.env" "new env"
  assert_content "$HAVEN_ROOT/var/data/vaultwarden/db.sqlite3" "new db"
  assert_content "$BEFORE$HAVEN_ROOT/etc/.env" "old env"
  assert_content "$WORK/moved" "$HAVEN_ROOT/etc
$HAVEN_ROOT/var/data/vaultwarden/db.sqlite3"

  assert_eq "$(restore_latest)" "$WORK"
  rollback_from "$WORK" > "$T/rolled"
  assert_content "$T/rolled" "$(cat "$WORK/moved")"
  assert_content "$HAVEN_ROOT/etc/.env" "old env"
  assert_content "$HAVEN_ROOT/var/data/vaultwarden/db.sqlite3" "old db"
  assert_content "$WORK/after$HAVEN_ROOT/etc/.env" "new env"
  assert_eq "$(restore_latest)" "" "a rolled-back restore is not offered again"
  assert_fails rollback_from "$WORK"
  assert_contains "$T/failed" "rolled back already"
}

test_common_restore_latest_takes_the_newest() {
  load hearth
  mkdir -p "$HAVEN_ROOT/var/restore/20261201T010000Z" "$HAVEN_ROOT/var/restore/20261227T120000Z" \
    "$HAVEN_ROOT/var/restore/20261227T130000Z"
  echo /x > "$HAVEN_ROOT/var/restore/20261201T010000Z/moved"
  echo /x > "$HAVEN_ROOT/var/restore/20261227T120000Z/moved"
  # 13:00 moved nothing (a list-archives or a failed extract): not a candidate.
  assert_eq "$(restore_latest)" "$HAVEN_ROOT/var/restore/20261227T120000Z"
}

test_common_move_aside_rules() {
  load hearth
  restore_dir
  move_aside "$HAVEN_ROOT/not-there"
  assert_missing "$WORK/moved"
  assert_fails move_aside relative/path
  assert_contains "$T/failed" "not an absolute path"
  live "$HAVEN_ROOT/etc/a" "a"
  live "$T/src" "b"
  assert_fails put_in_place "$T/src" "$HAVEN_ROOT/etc/a"
  assert_contains "$T/failed" "move it aside first"
}

test_common_on_exit_runs_all_last_first_and_keeps_the_code() {
  load hearth
  local rc=0
  (
    on_exit 'echo first >> "$T/order"'
    on_exit 'echo second >> "$T/order"'
    exit 3
  ) || rc=$?
  assert_eq "$rc" 3 "exit code"
  assert_content "$T/order" "second
first"
}

test_common_arguments() {
  load hearth
  one_of restore-database list-archives restore-database
  assert_fails one_of drop-everything list-archives restore-database
  assert_contains "$T/failed" "'drop-everything' is not one of: list-archives restore-database"
  require_arg target authentik
  assert_fails require_arg target ""
  assert_contains "$T/failed" "target is required"
}
