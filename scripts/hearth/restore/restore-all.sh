#!/usr/bin/env bash
# =============================================================================
# Hearth: restore everything from a Borg archive (after a total loss: run
# 21 init, 22 config and 23 deploy first).
#
#   restore-all.sh [target] [archive|latest]   (target ignored)
#
# Stops:   the whole stack.
# Changes: every volume (etc, authentik-media, vaultwarden-data, ksuite), then
#          both databases (authentik, vaultwarden), as restore-volume and
#          restore-database do, into one restore folder. What the archive
#          does not hold stays as it is, with a warning.
# Undo:    restore-rollback; restore-cleanup removes the kept copy.
# Run by "24 - Hearth - Restore" through scripts/run-remote.sh.
# =============================================================================
set -euo pipefail

borg_env
ARCHIVE="$(borg_archive "${2:-latest}" hearth)"
restore_dir
archive_contents
summary "archive $ARCHIVE: everything, restore folder $WORK"
for target in "${HEARTH_DATABASES[@]}"; do
  log "$target database in the archive: $(hearth_database_source "$target")"
done

on_exit hearth_failed_hint
hearth_stop
for target in "${HEARTH_VOLUMES[@]}"; do hearth_restore_volume "$target"; done
for target in "${HEARTH_DATABASES[@]}"; do hearth_restore_database "$target"; done
hearth_start
summary "done: check Hearth; undo with restore-rollback, then remove the kept copy with restore-cleanup"
