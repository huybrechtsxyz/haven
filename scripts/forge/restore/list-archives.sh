#!/usr/bin/env bash
# =============================================================================
# Forge: list the Borg archives, what the newest one holds (the databases and
# the volumes, as restore targets), and the restore folders kept on Forge.
#
#   list-archives.sh [target] [archive]   (both ignored)
#
# Stops nothing, changes nothing. Run by "34 - Forge - Restore"
# (.github/workflows/forge-restore.yml) through scripts/run-remote.sh, with
# BORG_PASSPHRASE and BORG_REPO.
# =============================================================================
set -euo pipefail

borg_env
section "archives"
borg list "$BORG_REPO"
COUNT="$(borg list --short --glob-archives 'forge-*' "$BORG_REPO" | wc -l)"
ARCHIVE="$(borg_archive latest forge)"
summary "$COUNT archives, the latest $ARCHIVE"

# What the latest archive holds, read into a throwaway folder (no restore
# folder: nothing is restored).
# shellcheck disable=SC2034 # read by archive_contents
WORK="$(mktemp -d)"
on_exit 'rm -rf "${WORK:?}"'
archive_contents
section "restore targets in $ARCHIVE"
DATABASES="$(forge_archive_databases | tr '\n' ' ' | sed 's/ $//')"
VOLUMES="$(forge_archive_volumes | tr '\n' ' ' | sed 's/ $//')"
echo "databases: ${DATABASES:-(none)}"
echo "volumes:   ${VOLUMES:-(none)}"
summary "databases in $ARCHIVE: ${DATABASES:-none}"
summary "volumes in $ARCHIVE: ${VOLUMES:-none}"

section "restore folders in $RESTORE_ROOT"
FOLDERS="$(restore_folders)"
if [[ -z "$FOLDERS" ]]; then
  echo "(none)"
  summary "no restore folders on Forge"
else
  echo "$FOLDERS"
  while IFS= read -r line; do summary "restore folder $line"; done <<< "$FOLDERS"
fi
