#!/usr/bin/env bash
# =============================================================================
# Hearth: undo the newest restore that was not rolled back yet.
#
#   restore-rollback.sh [target] [archive]   (both ignored)
#
# Stops:   the services the restore stopped (its "stopped" list; the whole
#          stack for a restore that has no list).
# Changes: every path the restore moved aside (its "moved" list) goes back
#          from before/; the restored copies go to after/ in the same
#          restore folder.
# Undo:    run the restore again.
# Run by "24 - Hearth - Restore" through scripts/run-remote.sh.
# =============================================================================
set -euo pipefail

DIR="$(restore_latest)"
[[ -n "$DIR" ]] || die "no restore to roll back in $RESTORE_ROOT (each was rolled back, or restore-cleanup removed them)"
summary "rolling back $(basename "$DIR")"
section "paths to put back"
cat "$DIR/moved"

STOPPED="$(hearth_stopped "$DIR")"
SERVICES=()
[[ "$STOPPED" == "all" ]] || read -ra SERVICES <<< "$STOPPED"
if [[ "$STOPPED" == "all" || ${#SERVICES[@]} -gt 0 ]]; then hearth_stop "${SERVICES[@]}"; fi
rollback_from "$DIR" > "$DIR/rolled-back"
while IFS= read -r path; do
  log "put back $path"
  summary "put back $path"
done < "$DIR/rolled-back"
if [[ "$STOPPED" == "all" || ${#SERVICES[@]} -gt 0 ]]; then hearth_start "${SERVICES[@]}"; fi
summary "done: the restored copies are in $DIR/after; restore-cleanup removes them"
