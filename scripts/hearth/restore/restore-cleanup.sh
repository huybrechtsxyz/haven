#!/usr/bin/env bash
# =============================================================================
# Hearth: delete every restore folder (the copies kept for restore-rollback),
# once a restore is checked.
#
#   restore-cleanup.sh [target] [archive]   (both ignored)
#
# Stops:   nothing.
# Changes: deletes /opt/haven/var/restore/*.
# Undo:    none: after this, restore-rollback has nothing to put back.
# Run by "24 - Hearth - Restore" through scripts/run-remote.sh.
# =============================================================================
set -euo pipefail

FOLDERS="$(restore_folders)"
if [[ -z "$FOLDERS" ]]; then
  summary "no restore folders on Hearth: nothing to remove"
  exit 0
fi
while IFS= read -r line; do
  name="${line%% *}"
  rm -rf "${RESTORE_ROOT:?}/${name:?}"
  log "removed $line"
  summary "removed $line"
done <<< "$FOLDERS"
