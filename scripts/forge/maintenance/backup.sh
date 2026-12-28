#!/usr/bin/env bash
# =============================================================================
# Forge: the nightly Borg backup, now.
#
#   backup.sh   (no arguments)
#
# First the backup-log report, then the installed /opt/haven/scripts/backup.sh
# (as the 02:30 cron job runs it, its output appended to
# /var/log/haven-backup-forge.log): the Postgres dumps, the k3s datastore,
# a tar per local-path PVC, borg create, prune, compact. Use it right before
# a one-way migration.
#
# Stops nothing (the apps keep running while their folders are read).
# Changes: a new archive; prune keeps the last archive per day, so the
# nightly archive of the same day goes. Undo: nothing to undo. Refuses while
# a backup runs; fails when backup.sh fails.
#
# Run by "35 - Forge - Maintenance" (.github/workflows/forge-maintenance.yml)
# through scripts/run-remote.sh.
# =============================================================================
set -euo pipefail

backup_report
backup_run
