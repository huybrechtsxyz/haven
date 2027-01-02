#!/usr/bin/env bash
# =============================================================================
# Forge: the monthly Borg repository check, now.
#
#   check-repo.sh   (no arguments)
#
# First root's cron entry for the check and the last check in
# /var/log/haven-borg-check-forge.log, then the installed /opt/haven/scripts/borg-check.sh
# (as the first-Sunday cron job runs it, its output appended to that log):
# borg check --verify-data, which reads the whole repository back from the
# Storage Box and checks every chunk. Pings the check's own Healthchecks.io
# check, as the cron run does.
#
# Stops nothing. Changes nothing in the repository: it never repairs (after a
# failed check a person reads the log; borg check --repair is by hand).
# Refuses while a backup or a check runs; fails when the check fails.
#
# Run by "35 - Forge - Maintenance" (.github/workflows/forge-maintenance.yml)
# through scripts/run-remote.sh.
# =============================================================================
set -euo pipefail

check_report
check_run
