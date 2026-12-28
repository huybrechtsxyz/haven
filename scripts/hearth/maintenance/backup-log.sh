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
# changed files, and per archive of the last 20 (borg info): user, start,
# files, size. A full Hearth archive has about 4000 files; one made as the
# haven user (no Authentik postgresql/ or media/) about 200.
#
# Borg uses the server's own passphrase file and repository. Run by
# "25 - Hearth - Maintenance" (.github/workflows/hearth-maintenance.yml)
# through scripts/run-remote.sh.
# =============================================================================
set -euo pipefail

backup_report
