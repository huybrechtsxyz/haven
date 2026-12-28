#!/usr/bin/env bash
# =============================================================================
# Hearth: the nightly Borg backup, now.
#
#   backup.sh   (no arguments)
#
# First the backup-log report, then the installed /opt/haven/scripts/backup.sh
# (as the 02:00 cron job runs it, its output appended to
# /var/log/haven-backup.log): dumps the Authentik database and copies the
# Vaultwarden one, borg create, prune, compact. Use it right before a one-way
# migration.
#
# Stops nothing. Changes: a new archive; prune keeps the last archive per
# day, so the nightly archive of the same day goes. Undo: nothing to undo.
# Refuses while a backup runs; fails when backup.sh fails.
#
# Run by "25 - Hearth - Maintenance" (.github/workflows/hearth-maintenance.yml)
# through scripts/run-remote.sh.
# =============================================================================
set -euo pipefail

backup_report
backup_run
