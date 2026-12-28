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
