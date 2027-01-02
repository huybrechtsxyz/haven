# shellcheck shell=bash
# =============================================================================
# Shared helpers for the scripts under scripts/hearth and scripts/forge.
#
# Not run on its own: scripts/run-remote.sh sends this file, the server's lib
# (hearth.sh or forge.sh) and one action script to the server over SSH stdin,
# in that order, after the exported secrets. The remote shell reads all of
# stdin before it runs anything (bash -c 'eval "$(cat)"'), so no command in a
# script can read the rest of it, and a secret never appears on a command
# line.
#
# HAVEN_ROOT (default /opt/haven) moves every path, so scripts/test/run.sh can
# run the scripts in a temporary folder against stand-ins for borg, docker and
# kubectl.
# =============================================================================

H="${HAVEN_ROOT:-/opt/haven}"
HAVEN_SERVER="${HAVEN_SERVER:-unknown}"
HAVEN_ACTION="${HAVEN_ACTION:-$(basename "${0:-haven}" .sh)}"

# ---------------------------------------------------------------------------
# Output
# ---------------------------------------------------------------------------

# A timestamp on every line: an action can run for minutes.
log() { echo "[$(date --utc +%Y-%m-%dT%H:%M:%SZ)] $HAVEN_SERVER $HAVEN_ACTION — $*"; }
warn() { echo "::warning::$*" >&2; }
die() { echo "::error::$*" >&2; exit 1; }

# A section header, folded in the GitHub log.
section() { echo "=== $*"; }

# A line for the run's summary page: the run-remote action copies every
# "[summary]" line to $GITHUB_STEP_SUMMARY.
summary() { echo "[summary] $*"; }

# ---------------------------------------------------------------------------
# Exit handlers: each script adds its own; all of them run, last added first.
# HAVEN_RC holds the script's exit code while they run.
# ---------------------------------------------------------------------------

_HAVEN_ON_EXIT=()
on_exit() {
  _HAVEN_ON_EXIT=("$*" "${_HAVEN_ON_EXIT[@]}")
  trap _haven_run_on_exit EXIT
}
_haven_run_on_exit() {
  local rc=$? cmd
  # shellcheck disable=SC2034 # read by the handlers
  HAVEN_RC=$rc
  for cmd in "${_HAVEN_ON_EXIT[@]}"; do
    eval "$cmd" || true
  done
  return "$rc"
}

# ---------------------------------------------------------------------------
# Arguments
# ---------------------------------------------------------------------------

# require_arg NAME VALUE: dies with "NAME is required" when VALUE is empty.
require_arg() { [[ -n "${2:-}" ]] || die "$1 is required"; }

# one_of VALUE CHOICE...: dies unless VALUE is one of the choices.
one_of() {
  local value="$1" choice
  shift
  for choice in "$@"; do
    [[ "$value" == "$choice" ]] && return 0
  done
  die "'$value' is not one of: $*"
}

# ---------------------------------------------------------------------------
# Borg
# ---------------------------------------------------------------------------

# borg_env: checks BORG_PASSPHRASE and BORG_REPO (sent by run-remote.sh) and
# sets BORG_RSH to the server's Storage Box key.
borg_env() {
  [[ -n "${BORG_PASSPHRASE:-}" ]] || die "BORG_PASSPHRASE is not set"
  [[ -n "${BORG_REPO:-}" ]] || die "BORG_REPO is not set"
  export BORG_PASSPHRASE BORG_REPO
  export BORG_RSH="${BORG_RSH:-ssh -i $H/.ssh/borg_ed25519 -p 23 -o StrictHostKeyChecking=yes}"
}

# borg_archive NAME|latest PREFIX: prints the archive name; for "latest" (or
# empty) the newest PREFIX-* archive in the repository.
borg_archive() {
  local name="${1:-latest}" prefix="$2" found
  if [[ "$name" != "latest" ]]; then
    [[ "$name" == "$prefix-"* ]] || die "archive '$name' does not start with $prefix-"
    echo "$name"
    return
  fi
  found="$(borg list --short --glob-archives "$prefix-*" --last 1 "$BORG_REPO")"
  [[ -n "$found" ]] || die "no $prefix-* archive in the repository"
  echo "$found"
}

# borg_extract ARCHIVE DEST PATH...: extracts PATHs (relative to the archive
# root, so without the leading slash) of ARCHIVE into DEST.
borg_extract() {
  local archive="$1" dest="$2"
  shift 2
  mkdir -p "$dest"
  (cd "$dest" && borg extract "$BORG_REPO::$archive" "$@")
}

# borg_stream PATH: writes the absolute file PATH of $ARCHIVE to stdout,
# so a dump or a tar goes straight into psql or tar and never lands on disk.
borg_stream() { borg extract --stdout "$BORG_REPO::$ARCHIVE" "${1#/}"; }

# archive_contents: lists every path in $ARCHIVE into $WORK/contents (after
# restore_dir), for in_archive. borg extract fails on a path the archive
# does not hold, so a script asks first.
archive_contents() { borg list --short "$BORG_REPO::$ARCHIVE" > "$WORK/contents"; }

# in_archive PATH: is the absolute PATH (file or folder) in the archive?
in_archive() { grep -qxF -- "${1#/}" "$WORK/contents"; }

# extract PATH...: extracts the absolute PATHs of $ARCHIVE into $EXTRACT;
# PATH ends up at $EXTRACT$PATH.
extract() {
  local path rels=()
  for path in "$@"; do rels+=("${path#/}"); done
  borg_extract "$ARCHIVE" "$EXTRACT" "${rels[@]}"
}

# ---------------------------------------------------------------------------
# Restore folders: /opt/haven/var/restore/<time>/{archive,before,moved}
#
# archive/  what borg extracted; removed when the script ends (it can hold
#           plaintext database dumps).
# before/   every live file or folder a restore replaced, under its absolute
#           path (before/opt/haven/etc, before/var/lib/rancher/...); kept for
#           restore-rollback until restore-cleanup removes the folder.
# moved     the absolute paths moved to before/, one per line.
# stopped   Hearth: the Compose services the restore stopped ("all" for the
#           whole stack); restore-rollback stops only those.
# replicas  Forge: "namespace kind/name replicas" for every workload the
#           restore scaled down; restore-rollback scales the same ones.
# after/    what restore-rollback took away again (the restored copies).
# ---------------------------------------------------------------------------

RESTORE_ROOT="$H/var/restore"

# restore_dir: creates a new restore folder and sets WORK, EXTRACT and BEFORE.
# EXTRACT is removed on exit, and WORK too when nothing was moved aside.
restore_dir() {
  WORK="$RESTORE_ROOT/$(date --utc +%Y%m%dT%H%M%SZ)"
  if [[ -e "$WORK" ]]; then
    sleep 1
    WORK="$RESTORE_ROOT/$(date --utc +%Y%m%dT%H%M%SZ)"
  fi
  [[ -e "$WORK" ]] && die "$WORK exists already: wait a second and run again"
  EXTRACT="$WORK/archive"
  BEFORE="$WORK/before"
  mkdir -p "$EXTRACT" "$BEFORE"
  chmod 0700 "$RESTORE_ROOT" "$WORK"
  on_exit 'rm -rf "${EXTRACT:?}"; [[ -f "$WORK/moved" ]] || rm -rf "${WORK:?}"'
}

# ---------------------------------------------------------------------------
# Restore test (x4 restore-test, Plan B step 33): the newest archive restored
# into throwaway copies and checked; nothing live changes. Each check reports
# ok or FAILED; rt_result fails the run when one failed.
# ---------------------------------------------------------------------------

RT_FAILED=0
rt_ok() { summary "ok: $*"; }
rt_fail() {
  warn "restore test: $*"
  summary "FAILED: $*"
  RT_FAILED=$((RT_FAILED + 1))
}
# rt_count VALUE: is VALUE a number above 0?
rt_count() { [[ "$1" =~ ^[0-9]+$ && "$1" -gt 0 ]]; }
rt_result() {
  [[ $RT_FAILED -eq 0 ]] || die "$RT_FAILED restore test check(s) failed: see the FAILED lines"
  summary "restore test of $ARCHIVE passed; nothing live was changed"
}

# rt_tars DIR: every tar under DIR (relative to $H) in the archive, streamed
# from Borg through tar t: each must read to the end and list something.
rt_tars() {
  local dir="${H#/}/$1" path n tz found=0
  while IFS= read -r path; do
    found=1
    tz=""
    [[ "$path" == *.gz ]] && tz=z
    set +e
    borg_stream "/$path" | tar "t${tz}f" - > "$WORK/tar-list" 2>/dev/null
    local pipe_rc=("${PIPESTATUS[@]}")
    set -e
    n="$(wc -l < "$WORK/tar-list" | tr -d ' ')"
    rm -f "$WORK/tar-list"
    if [[ "${pipe_rc[0]}" -ne 0 || "${pipe_rc[1]}" -ne 0 ]]; then
      rt_fail "$(basename "$path"): the tar does not read (borg exit ${pipe_rc[0]}, tar exit ${pipe_rc[1]})"
    elif [[ "$n" -eq 0 ]]; then
      rt_fail "$(basename "$path"): the tar is empty"
    else
      rt_ok "$(basename "$path"): $n entries"
    fi
  done < <(grep -E "^$dir/[^/]+\.tar(\.gz)?\$" "$WORK/contents" || true)
  [[ $found -eq 1 ]] || rt_fail "no tar under $1 in $ARCHIVE"
}

# restore_latest: prints the newest restore folder that moved something
# aside and was not rolled back yet, or nothing.
restore_latest() {
  local dir
  [[ -d "$RESTORE_ROOT" ]] || return 0
  for dir in $(find "$RESTORE_ROOT" -mindepth 2 -maxdepth 2 -type f -name moved -printf '%h\n' | sort -r); do
    [[ -e "$dir/after" ]] || { echo "$dir"; return 0; }
  done
}

_abs() { [[ "$1" == /* ]] || die "not an absolute path: $1"; }

# move_aside PATH: moves the live PATH (absolute) to $BEFORE/PATH, if it
# exists, and records it in $WORK/moved.
move_aside() {
  local path="$1"
  _abs "$path"
  [[ -e "$path" || -L "$path" ]] || return 0
  [[ -e "$BEFORE$path" ]] && die "$BEFORE$path exists already"
  mkdir -p "$(dirname "$BEFORE$path")"
  mv "$path" "$BEFORE$path"
  echo "$path" >> "$WORK/moved"
}

# set_aside PATH: move_aside, unless a folder above PATH was moved aside in
# this restore already: then the live PATH is a restored copy, and it is
# deleted (the original is in before/ with its folder).
set_aside() {
  local path="$1" moved
  _abs "$path"
  if [[ -f "$WORK/moved" ]]; then
    while IFS= read -r moved; do
      if [[ "$path" == "$moved"/* ]]; then
        rm -rf "$path"
        return 0
      fi
    done < "$WORK/moved"
  fi
  move_aside "$path"
}

# put_in_place SRC PATH: moves SRC to PATH; PATH must be gone (moved aside).
put_in_place() {
  local src="$1" path="$2"
  _abs "$path"
  [[ -e "$src" ]] || die "$src does not exist"
  [[ -e "$path" || -L "$path" ]] && die "$path is still there: move it aside first"
  mkdir -p "$(dirname "$path")"
  mv "$src" "$path"
}

# swap_in SRC PATH: the live PATH to $BEFORE, then SRC in its place.
swap_in() {
  move_aside "$2"
  put_in_place "$1" "$2"
  log "restored $2 (previous copy in $BEFORE$2)"
}

# rollback_from DIR: puts every path DIR/moved lists back from DIR/before;
# what is there now goes to DIR/after. Prints each path it puts back.
rollback_from() {
  local dir="$1" path
  [[ -f "$dir/moved" ]] || die "$dir/moved does not exist: nothing was moved aside there"
  [[ -e "$dir/after" ]] && die "$dir was rolled back already ($dir/after exists)"
  mkdir -p "$dir/after"
  while IFS= read -r path; do
    [[ -n "$path" ]] || continue
    [[ -e "$dir/before$path" || -L "$dir/before$path" ]] || die "$dir/before$path is missing"
    if [[ -e "$path" || -L "$path" ]]; then
      mkdir -p "$(dirname "$dir/after$path")"
      mv "$path" "$dir/after$path"
    fi
    mkdir -p "$(dirname "$path")"
    mv "$dir/before$path" "$path"
    echo "$path"
  done < "$dir/moved"
}

# restore_folders: one line per restore folder: name, size, state.
restore_folders() {
  local dir state
  [[ -d "$RESTORE_ROOT" ]] || return 0
  for dir in "$RESTORE_ROOT"/*/; do
    [[ -d "$dir" ]] || continue
    dir="${dir%/}"
    if [[ -e "$dir/after" ]]; then state="rolled back"
    elif [[ -f "$dir/moved" ]]; then state="kept for restore-rollback"
    else state="nothing moved aside"; fi
    printf '%s  %s  %s\n' "$(basename "$dir")" "$(du -sh "$dir" | cut -f1)" "$state"
  done
}

# ---------------------------------------------------------------------------
# The nightly backup (x5 backup-log and backup): the backup.sh that x2 config
# installs, what starts it and its log; the server's lib sets BACKUP_LOG.
# Borg runs with the server's own passphrase file and repository (what cron
# uses): nothing comes from the runner. HAVEN_ETC and HAVEN_LOG_DIR move
# /etc and /var/log for the tests.
# ---------------------------------------------------------------------------

BACKUP_SCRIPT="$H/scripts/backup.sh"
BACKUP_PASSPHRASE_FILE="$H/.borg_passphrase"
SYS_ETC="${HAVEN_ETC:-/etc}"
# shellcheck disable=SC2034 # the servers' libs set BACKUP_LOG from it
LOG_DIR="${HAVEN_LOG_DIR:-/var/log}"

# Both servers' backup.sh log "<name> — starting archive <archive>" and
# "<name> — completed successfully".
_BACKUP_START='— starting archive '
_BACKUP_DONE='— completed successfully'

# backup_starters: everything that can start backup.sh (every user's
# crontab, /etc/crontab and /etc/cron.d, systemd timers) and a backup or
# borg running now. A summary line per entry that is not a comment; a timer
# only when it names haven or backup.sh (Ubuntu has its own
# dpkg-db-backup.timer).
backup_starters() {
  local u line found=0
  section "crontabs that mention backup (every user)"
  for u in $(cut -d: -f1 "$SYS_ETC/passwd"); do
    while IFS= read -r line; do
      echo "crontab $u: $line"
      [[ "$line" =~ ^[[:space:]]*# ]] && continue
      summary "started by crontab $u: $line"
      found=$((found + 1))
    done < <(crontab -u "$u" -l 2>/dev/null | grep -a 'backup' || true)
  done
  section "$SYS_ETC/crontab and $SYS_ETC/cron.d"
  while IFS= read -r line; do
    echo "$line"
    [[ "${line#*:}" =~ ^[[:space:]]*# ]] && continue
    summary "started by ${line%%:*}: ${line#*:}"
    found=$((found + 1))
  done < <(grep -aH 'backup' "$SYS_ETC/crontab" "$SYS_ETC"/cron.d/* 2>/dev/null || true)
  section "systemd timers that mention backup"
  while IFS= read -r line; do
    echo "$line"
    [[ "$line" == *haven* || "$line" == *backup.sh* ]] || continue
    summary "started by systemd timer: $line"
    found=$((found + 1))
  done < <(systemctl list-timers --all --no-pager 2>/dev/null | grep -i 'backup' || true)
  if [[ $found -eq 0 ]]; then
    warn "nothing starts backup.sh: no crontab entry and no timer"
    summary "nothing starts backup.sh"
  fi
  section "backup.sh or borg running now"
  pgrep -af 'backup\.sh|borg' || echo "(none)"
}

# backup_last_runs: the last two runs in $BACKUP_LOG, without borg's list of
# changed files and without the lines that name the Storage Box (the run
# logs are public), and a summary line for the last one.
backup_last_runs() {
  local from
  section "$BACKUP_LOG: the last two runs, without borg's list of changed files and the repository address"
  if [[ ! -f "$BACKUP_LOG" ]]; then
    echo "(no $BACKUP_LOG)"
    summary "no backup log ($BACKUP_LOG)"
    return 0
  fi
  # A run that logged the same archive twice (two starts in one minute)
  # counts as one run.
  from="$(awk -v start="$_BACKUP_START" 'index($0, start) { if ($NF != last) { k++; first[k] = NR }; last = $NF }
              END { print (k >= 2 ? first[k-1] : (k == 1 ? first[1] : 1)) }' "$BACKUP_LOG")"
  tail -n +"$from" "$BACKUP_LOG" | _backup_filter
  backup_last_result
}

# _backup_filter: backup.sh output without borg's list of changed files, its
# cache messages and the lines that name the Storage Box (the run logs are
# public). The log file on the server keeps everything.
_backup_filter() {
  grep -av -e '^[AME] /' -e '^Reading cached archive chunk index' \
           -e '^Fetching and building archive index' -e '^Merging into master chunks index' \
           -e '^Creating archive at ' -e '^Repository: ' \
    || true
}

# backup_last_result: a summary line for the last run in $BACKUP_LOG: its
# archive, when it started, whether it completed, and how many WARNING lines
# it wrote (both servers' backup.sh warn and carry on when one part fails:
# a database dump, a PVC tar).
backup_last_result() {
  local n line archive started warnings note=""
  n="$(grep -anF -- "$_BACKUP_START" "$BACKUP_LOG" 2>/dev/null | tail -n 1 | cut -d: -f1 || true)"
  if [[ -z "$n" ]]; then
    summary "no run in $BACKUP_LOG"
    return 0
  fi
  line="$(sed -n "${n}p" "$BACKUP_LOG")"
  archive="${line##* }"
  started="$(sed -n 's/^\[\([^]]*\)\].*/\1/p' <<< "$line")"
  warnings="$(tail -n +"$n" "$BACKUP_LOG" | grep -ac '^WARNING' || true)"
  [[ "${warnings:-0}" -eq 0 ]] || note=", $warnings WARNING lines: see the log"
  if tail -n +"$n" "$BACKUP_LOG" | grep -aqF -- "$_BACKUP_DONE"; then
    summary "last run: $archive (started ${started:-?}), completed successfully$note"
  else
    summary "last run: $archive (started ${started:-?}), did not complete: see the log"
  fi
}

# backup_archives: user, start, files and size of the last 20 archives
# (borg info), with the installed script's repository and the server's
# passphrase file; a summary line for the newest and the users.
backup_archives() {
  local out info
  section "borg info --last 20 (user, start, files and size per archive)"
  if [[ ! -r "$BACKUP_SCRIPT" || ! -r "$BACKUP_PASSPHRASE_FILE" ]]; then
    echo "(no $BACKUP_SCRIPT or no passphrase file)"
    summary "borg info skipped: no backup.sh or passphrase file installed"
    return 0
  fi
  if ! out="$(
    BORG_PASSPHRASE="$(cat "$BACKUP_PASSPHRASE_FILE")"
    export BORG_PASSPHRASE
    eval "$(grep -E '^export BORG_(RSH|REPO)=' "$BACKUP_SCRIPT")"
    borg info --last 20 "$BORG_REPO" 2>&1
  )"; then
    echo "$out" | tail -n 5
    warn "borg info failed"
    summary "borg info failed"
    return 0
  fi
  info="$(grep -aE '^(Archive name|Username|Time \(start\)|Number of files|This archive):' <<< "$out" || true)"
  echo "$info"
  awk -F': ' '/^Archive name:/ { n = $2 } /^Username:/ { u = $2; users[u]++ } /^Number of files:/ { f = $2 }
              END { if (n != "") print "[summary] newest archive: " n " by " u ", " f " files" }' <<< "$info"
  awk -F': ' '/^Username:/ { if (!(($2) in c)) order[++k] = $2; c[$2]++; total++ }
              END { if (total) { s = ""; for (i = 1; i <= k; i++) s = s (i > 1 ? ", " : "") order[i] " " c[order[i]];
                    print "[summary] last " total " archives by user: " s } }' <<< "$info"
}

# backup_report: backup_starters, backup_last_runs, backup_archives and the
# last repository check.
backup_report() {
  section "server time: $(date) / $(date --utc)"
  backup_starters
  backup_last_runs
  backup_archives
  check_last_result
}

# backup_run: runs the installed backup.sh now, as cron does (its whole
# output appended to $BACKUP_LOG; shown here through _backup_filter), and
# fails when it fails. Refuses while a backup runs.
backup_run() {
  local rc=0
  if [[ ! -x "$BACKUP_SCRIPT" ]]; then
    section "$H/scripts"; ls -la "$H/scripts" 2>&1 || true
    section "borg"; command -v borg || echo "(borg not installed)"
    die "$BACKUP_SCRIPT is not installed: x2 config installs it with configure_borg"
  fi
  if pgrep -f "$BACKUP_SCRIPT" >/dev/null 2>&1; then
    die "a backup is running already (see 'backup.sh or borg running now' above)"
  fi
  section "running $BACKUP_SCRIPT (its output also goes to $BACKUP_LOG)"
  "$BACKUP_SCRIPT" 2>&1 | tee -a "$BACKUP_LOG" | _backup_filter || rc=${PIPESTATUS[0]}
  backup_last_result
  [[ $rc -eq 0 ]] || die "$BACKUP_SCRIPT failed (exit $rc)"
}

# ---------------------------------------------------------------------------
# The monthly repository check (x5 check-repo, Plan B step 32): the
# borg-check.sh that x2 config installs (borg check --verify-data, with the
# server's own passphrase file and repository, as cron runs it) and its log;
# the server's lib sets CHECK_LOG.
# ---------------------------------------------------------------------------

CHECK_SCRIPT="$H/scripts/borg-check.sh"

# Both servers' borg-check.sh log "haven-borg-check — starting borg check
# of the <server> repository" and "haven-borg-check — borg check passed".
_CHECK_START='— starting borg check'
_CHECK_DONE='— borg check passed'

# _check_filter: borg-check.sh output without the lines that name the
# Storage Box (the run logs are public). The log on the server keeps them.
_check_filter() { grep -av -e 'your-storagebox' -e '^Repository: ' || true; }

# check_last_result: a summary line for the last check in $CHECK_LOG.
check_last_result() {
  local n line started
  n="$(grep -anF -- "$_CHECK_START" "$CHECK_LOG" 2>/dev/null | tail -n 1 | cut -d: -f1 || true)"
  if [[ -z "$n" ]]; then
    summary "no repository check in $CHECK_LOG"
    return 0
  fi
  line="$(sed -n "${n}p" "$CHECK_LOG")"
  started="$(sed -n 's/^\[\([^]]*\)\].*/\1/p' <<< "$line")"
  if tail -n +"$n" "$CHECK_LOG" | grep -aqF -- "$_CHECK_DONE"; then
    summary "last repository check: started ${started:-?}, passed"
  else
    summary "last repository check: started ${started:-?}, did not pass: see the log"
  fi
}

# check_report: root's cron entry for borg-check.sh and the last check in
# $CHECK_LOG.
check_report() {
  local line n found=0
  section "server time: $(date) / $(date --utc)"
  section "root's crontab: borg-check"
  while IFS= read -r line; do
    echo "$line"
    [[ "$line" =~ ^[[:space:]]*# ]] && continue
    summary "repository check started by crontab root: $line"
    found=1
  done < <(crontab -u root -l 2>/dev/null | grep -a 'borg-check' || true)
  if [[ $found -eq 0 ]]; then
    warn "nothing starts borg-check.sh: x2 config installs it with configure_borg"
    summary "nothing starts borg-check.sh"
  fi
  section "$CHECK_LOG: the last check"
  n="$(grep -anF -- "$_CHECK_START" "$CHECK_LOG" 2>/dev/null | tail -n 1 | cut -d: -f1 || true)"
  if [[ -n "$n" ]]; then
    tail -n +"$n" "$CHECK_LOG" | _check_filter
  else
    echo "(no check yet)"
  fi
  check_last_result
}

# check_run: runs the installed borg-check.sh now (its whole output appended
# to $CHECK_LOG; shown here through _check_filter), and fails when it fails.
# Refuses while a backup or a check runs.
check_run() {
  local rc=0
  [[ -x "$CHECK_SCRIPT" ]] || die "$CHECK_SCRIPT is not installed: x2 config installs it with configure_borg"
  if pgrep -f "$BACKUP_SCRIPT|$CHECK_SCRIPT" >/dev/null 2>&1; then
    die "a backup or a repository check is running already: try again later"
  fi
  section "running $CHECK_SCRIPT (its output also goes to $CHECK_LOG)"
  "$CHECK_SCRIPT" 2>&1 | tee -a "$CHECK_LOG" | _check_filter || rc=${PIPESTATUS[0]}
  check_last_result
  [[ $rc -eq 0 ]] || die "$CHECK_SCRIPT failed (exit $rc)"
}

# ---------------------------------------------------------------------------
# PostgreSQL (x6 postgres-reindex)
# ---------------------------------------------------------------------------

# postgres_reindex LABEL USER EXEC...: rebuilds every index of the Postgres
# that EXEC reaches ("docker exec CONTAINER" on Hearth, "kubectl exec -n NS
# deploy/D --" on Forge) with reindexdb --all --concurrently, so the apps
# keep running; then checks every database for invalid indexes (a concurrent
# rebuild that fails leaves an invalid *_ccnew index) and returns 1 when one
# is left or reindexdb fails. Every step checks its own exit code: a caller's
# "postgres_reindex ... || die" turns set -e off in here. System catalogs
# cannot be rebuilt concurrently: reindexdb skips them with a warning, which
# is expected.
postgres_reindex() {
  local label="$1" user="$2" version dbs db bad count=0 rc=0
  shift 2
  version="$("$@" psql -U "$user" -d postgres -Atc 'SHOW server_version')" ||
    { echo "::error::$label: cannot reach PostgreSQL"; summary "$label: cannot reach PostgreSQL"; return 1; }
  section "$label: PostgreSQL $version"
  log "$label: reindexing every database"
  if ! "$@" reindexdb -U "$user" --all --concurrently; then
    echo "::error::$label: reindexdb failed"
    summary "$label: reindexdb failed"
    rc=1
  fi
  dbs="$("$@" psql -U "$user" -d postgres -Atc 'SELECT datname FROM pg_database WHERE datallowconn')" ||
    { echo "::error::$label: cannot list the databases"; return 1; }
  for db in $dbs; do
    count=$((count + 1))
    bad="$("$@" psql -U "$user" -d "$db" -Atc 'SELECT indexrelid::regclass FROM pg_index WHERE NOT indisvalid' | tr '\n' ' ' | sed 's/ $//')" ||
      bad="(the check failed)"
    if [[ -n "$bad" ]]; then
      echo "::error::$label database $db has invalid indexes: $bad"
      summary "$label: database $db has invalid indexes: $bad"
      rc=1
    fi
  done
  [[ $rc -ne 0 ]] || summary "$label: PostgreSQL $version, $count databases reindexed, no invalid indexes"
  return "$rc"
}
