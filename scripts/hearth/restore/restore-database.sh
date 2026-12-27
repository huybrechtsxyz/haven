#!/usr/bin/env bash
# =============================================================================
# Hearth: restore one database from a Borg archive.
#
#   restore-database.sh <authentik|vaultwarden> [archive|latest]
#
# Stops:   authentik: authentik-server, -worker, -db; vaultwarden: vaultwarden.
# Changes: authentik: var/data/authentik/postgresql is moved aside, a new
#          empty Postgres starts and the archive's dump is loaded into it.
#          vaultwarden: var/data/vaultwarden/db.sqlite3* are moved aside and
#          the archive's copy is put in place. Archives from before
#          2026-12-27 hold the raw database files: those are put back.
#          Nothing else changes (media, attachments, etc stay).
# Undo:    restore-rollback; restore-cleanup removes the kept copy.
# Run by "24 - Hearth - Restore" through scripts/run-remote.sh.
# =============================================================================
set -euo pipefail

TARGET="${1:-}"
[[ "$TARGET" == "-" ]] && TARGET=""
require_arg target "$TARGET"
[[ "$(hearth_target_kind "$TARGET")" == "database" ]] ||
  die "$TARGET is a volume: use restore-volume"

borg_env
ARCHIVE="$(borg_archive "${2:-latest}" hearth)"
restore_dir
archive_contents
SOURCE="$(hearth_database_source "$TARGET")"
[[ "$SOURCE" != "none" ]] || die "$ARCHIVE holds no $TARGET database"
summary "archive $ARCHIVE: database $TARGET ($SOURCE), restore folder $WORK"

read -ra SERVICES <<< "$(hearth_target_services "$TARGET")"
on_exit hearth_failed_hint
hearth_stop "${SERVICES[@]}"
hearth_restore_database "$TARGET"
hearth_start "${SERVICES[@]}"
summary "done: check $TARGET; undo with restore-rollback, then remove the kept copy with restore-cleanup"
