#!/usr/bin/env bash
# =============================================================================
# Forge: restore one local-path volume (PVC) from a Borg archive.
#
#   restore-volume.sh <namespace>/<pvc> [archive|latest]
#
# Stops:   the deployments and statefulsets that mount the PVC.
# Changes: the archive's tar is unpacked into a new folder, streamed from
#          Borg, and the PVC's live folder is moved aside for it, so the
#          result is the archive's state, not a mix. The three Postgres PVCs
#          are refused: use restore-database.
# Undo:    restore-rollback; restore-cleanup removes the kept copy.
# Run by "34 - Forge - Restore" through scripts/run-remote.sh.
# =============================================================================
set -euo pipefail

TARGET="${1:-}"
[[ "$TARGET" == "-" ]] && TARGET=""
require_arg target "$TARGET"
[[ "$(forge_target_kind "$TARGET")" == "volume" ]] ||
  die "$TARGET is a database: use restore-database"
NS="${TARGET%%/*}" PVC="${TARGET#*/}"
for db in "${FORGE_DATABASE_PVCS[@]}"; do
  [[ "$PVC" != "$db" ]] || die "$TARGET is a database volume: use restore-database"
done

borg_env
ARCHIVE="$(borg_archive "${2:-latest}" forge)"
restore_dir
archive_contents
[[ -n "$(forge_volume_file "$TARGET")" ]] || die "$ARCHIVE does not hold $TARGET"
pvc_host_path "$NS" "$PVC" >/dev/null
WORKLOADS_TEXT="$(pvc_workloads "$NS" "$PVC")"
WORKLOADS=()
[[ -z "$WORKLOADS_TEXT" ]] || mapfile -t WORKLOADS <<< "$WORKLOADS_TEXT"
summary "archive $ARCHIVE: volume $TARGET, stopped: ${WORKLOADS[*]:-nothing mounts it}, restore folder $WORK"

on_exit forge_failed_hint
for workload in "${WORKLOADS[@]}"; do scale_down "$NS" "$workload"; done
forge_restore_volume "$TARGET"
scale_up
summary "done: check $TARGET; undo with restore-rollback, then remove the kept copy with restore-cleanup"
