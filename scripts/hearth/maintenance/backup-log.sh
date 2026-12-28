#!/usr/bin/env bash
# =============================================================================
# Hearth: what starts the nightly backup, its last two runs, and the last 20
# archives.
#
#   backup-log.sh   (no arguments)
#
# Stops nothing, changes nothing. Reports every crontab entry, /etc/cron.d
# file and systemd timer that mentions backup, a backup or borg running now,
# the last two runs in /var/log/haven-backup.log without borg's list of
# changed files and the repository address, and per archive of the last 20
# (borg info): user, start, files, size. The user tells a full archive
# (root) from one made as the haven user (no Authentik media/, no database
# dump). File counts: about 3800 with the Authentik postgresql/ folder
# (before 2026-12-27), about 210 since it is a dump, about 210 as haven.
#
# Borg uses the server's own passphrase file and repository. Run by
# "25 - Hearth - Maintenance" (.github/workflows/hearth-maintenance.yml)
# through scripts/run-remote.sh.
# =============================================================================
set -euo pipefail

backup_report
