#!/usr/bin/env bash
# =============================================================================
# Forge: Nextcloud occ files:cleanup.
#
#   nextcloud-files-cleanup.sh   (no arguments)
#
# Removes file cache entries for files and folders that no longer exist on
# disk: the fix for a "ghost" file or folder that still shows in the Files
# app after it was deleted outside Nextcloud (on the storage itself instead
# of through the UI).
#
# Stops nothing. Changes: removes orphaned entries from Nextcloud's file
# cache; no file changes. Undo: nextcloud-files-scan reads the disk again.
#
# Run by "36 - Forge - Operations" (.github/workflows/forge-operations.yml)
# through scripts/run-remote.sh, alone or after nextcloud-files-scan.
# =============================================================================
set -euo pipefail

nextcloud_occ files:cleanup
