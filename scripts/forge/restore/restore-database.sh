#!/usr/bin/env bash
# =============================================================================
# Forge: restore one database from a Borg archive.
#
#   restore-database.sh <immich|nextcloud|firefly> [archive|latest]
#
# Stops:   the apps in the database's namespace that use it (immich-server,
#          nextcloud, firefly: every workload whose pod names the database
#          service), then its Postgres.
# Changes: the Postgres PVC folder is moved aside, the Postgres starts on an
#          empty folder and the archive's dump is loaded into it, streamed
#          from Borg (no dump on disk). Nothing else changes (photos,
#          documents, app volumes stay). For immich the folder moved aside
#          also holds data/14.bak.
# Undo:    restore-rollback; restore-cleanup removes the kept copy.
# Run by "34 - Forge - Restore" through scripts/run-remote.sh.
# =============================================================================
set -euo pipefail

TARGET="${1:-}"
[[ "$TARGET" == "-" ]] && TARGET=""
require_arg target "$TARGET"
[[ "$(forge_target_kind "$TARGET")" == "database" ]] ||
  die "$TARGET is a volume: use restore-volume"

borg_env
ARCHIVE="$(borg_archive "${2:-latest}" forge)"
restore_dir
archive_contents
in_archive "$H/$(forge_database_dump "$TARGET")" || die "$ARCHIVE holds no $TARGET dump"
forge_database "$TARGET"
pvc_host_path "$PG_NS" "$PG_DEPLOY" >/dev/null
APPS_TEXT="$(forge_database_apps "$TARGET")"
[[ -n "$APPS_TEXT" ]] ||
  die "no workload in $PG_NS uses $PG_DEPLOY: refusing to replace a database without knowing its apps"
mapfile -t APPS <<< "$APPS_TEXT"
summary "archive $ARCHIVE: database $TARGET, apps stopped: ${APPS[*]}, restore folder $WORK"

on_exit forge_failed_hint
for app in "${APPS[@]}"; do scale_down "$PG_NS" "$app"; done
forge_restore_database "$TARGET"
scale_up
summary "done: check $TARGET; undo with restore-rollback, then remove the kept copy with restore-cleanup"
