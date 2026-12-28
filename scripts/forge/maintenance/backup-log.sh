#!/usr/bin/env bash
# =============================================================================
# Forge: what starts the nightly backup, its last two runs, and the last 20
# archives.
#
#   backup-log.sh   (no arguments)
#
# Stops nothing, changes nothing. Reports every crontab entry, /etc/cron.d
# file and systemd timer that mentions backup, a backup or borg running now,
# the last two runs in /var/log/haven-backup-forge.log without borg's list
# of changed files and the repository address (with the count of WARNING
# lines: a database dump or PVC tar that failed while the run carried on),
# and per archive of the last 20 (borg info): user, start, files, size.
#
# Borg uses the server's own passphrase file and repository. Run by
# "35 - Forge - Maintenance" (.github/workflows/forge-maintenance.yml)
# through scripts/run-remote.sh.
# =============================================================================
set -euo pipefail

backup_report
