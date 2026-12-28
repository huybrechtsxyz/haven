#!/usr/bin/env bash
# =============================================================================
# Forge: undo the newest restore that was not rolled back yet.
#
#   restore-rollback.sh [target] [archive]   (both ignored)
#
# Stops:   the workloads the restore scaled down (its "replicas" list).
# Changes: every path the restore moved aside (its "moved" list) goes back
#          from before/; the restored copies go to after/ in the same
#          restore folder. The workloads go back to their recorded counts.
# Undo:    run the restore again.
# Run by "34 - Forge - Restore" through scripts/run-remote.sh.
# =============================================================================
set -euo pipefail

DIR="$(restore_latest)"
[[ -n "$DIR" ]] || die "no restore to roll back in $RESTORE_ROOT (each was rolled back, or restore-cleanup removed them)"
summary "rolling back $(basename "$DIR")"
section "paths to put back"
cat "$DIR/moved"

scale_down_recorded "$DIR/replicas"
rollback_from "$DIR" > "$DIR/rolled-back"
while IFS= read -r path; do
  log "put back $path"
  summary "put back $path"
done < "$DIR/rolled-back"
scale_up "$DIR/replicas"
summary "done: the restored copies are in $DIR/after; restore-cleanup removes them"
