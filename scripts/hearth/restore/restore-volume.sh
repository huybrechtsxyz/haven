#!/usr/bin/env bash
# =============================================================================
# Hearth: restore one folder from a Borg archive.
#
#   restore-volume.sh <etc|authentik-media|vaultwarden-data|ksuite> [archive|latest]
#
# Stops:   the services that use the folder (etc: the whole stack; ksuite:
#          none).
# Changes: the live folder is moved aside and the archive's one put in its
#          place, so the result is the archive's state, not a mix. A volume
#          never changes a database: vaultwarden-data keeps the live
#          db.sqlite3 (use restore-database vaultwarden for that).
# Undo:    restore-rollback; restore-cleanup removes the kept copy.
# Run by "24 - Hearth - Restore" through scripts/run-remote.sh.
# =============================================================================
set -euo pipefail

TARGET="${1:-}"
[[ "$TARGET" == "-" ]] && TARGET=""
require_arg target "$TARGET"
[[ "$(hearth_target_kind "$TARGET")" == "volume" ]] ||
  die "$TARGET is a database: use restore-database"

borg_env
ARCHIVE="$(borg_archive "${2:-latest}" hearth)"
restore_dir
archive_contents
in_archive "$(hearth_target_path "$TARGET")" || die "$ARCHIVE does not hold $TARGET"
summary "archive $ARCHIVE: volume $TARGET, restore folder $WORK"

on_exit hearth_failed_hint
if [[ "$TARGET" == "etc" ]]; then
  # The stack stops with the live configuration and starts with the restored.
  hearth_stop
  hearth_restore_volume "$TARGET"
  hearth_start
else
  read -ra SERVICES <<< "$(hearth_target_services "$TARGET")"
  # No services (ksuite): an empty record, so rollback stops nothing either.
  if [[ ${#SERVICES[@]} -eq 0 ]]; then : >> "$WORK/stopped"; else hearth_stop "${SERVICES[@]}"; fi
  hearth_restore_volume "$TARGET"
  [[ ${#SERVICES[@]} -eq 0 ]] || hearth_start "${SERVICES[@]}"
fi
summary "done: check $TARGET; undo with restore-rollback, then remove the kept copy with restore-cleanup"
