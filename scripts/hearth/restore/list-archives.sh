#!/usr/bin/env bash
# =============================================================================
# Hearth: list the Borg archives, and the restore folders kept on Hearth.
#
#   list-archives.sh [target] [archive]   (both ignored)
#
# Stops nothing, changes nothing. Run by "24 - Hearth - Restore"
# (.github/workflows/hearth-restore.yml) through scripts/run-remote.sh, with
# BORG_PASSPHRASE and BORG_REPO.
# =============================================================================
set -euo pipefail

borg_env
section "archives"
borg list "$BORG_REPO"
COUNT="$(borg list --short --glob-archives 'hearth-*' "$BORG_REPO" | wc -l)"
LATEST="$(borg list --short --glob-archives 'hearth-*' --last 1 "$BORG_REPO")"
summary "$COUNT archives, the latest $LATEST"

section "restore folders in $RESTORE_ROOT"
FOLDERS="$(restore_folders)"
if [[ -z "$FOLDERS" ]]; then
  echo "(none)"
  summary "no restore folders on Hearth"
else
  echo "$FOLDERS"
  while IFS= read -r line; do summary "restore folder $line"; done <<< "$FOLDERS"
fi
