#!/usr/bin/env bash
# =============================================================================
# Forge: Nextcloud occ files:scan --all.
#
#   nextcloud-files-scan.sh   (no arguments)
#
# Re-reads what is on disk now. Needed after anything writes into
# haven-data-docs outside Nextcloud's own upload or API (a folder made by
# Ansible, a new External Storage mount such as Media/Books, SMB writes):
# otherwise Nextcloud does not know the content exists.
#
# Stops nothing. Changes: Nextcloud's file cache, brought in line with the
# disk; no file changes. Undo: nothing to undo.
#
# Run by "36 - Forge - Operations" (.github/workflows/forge-operations.yml)
# through scripts/run-remote.sh, alone or before nextcloud-files-cleanup.
# =============================================================================
set -euo pipefail

nextcloud_occ files:scan --all
