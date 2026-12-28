#!/usr/bin/env bash
# =============================================================================
# Forge: restore everything from a Borg archive (after a total loss: run
# 31 init, 32 config and 33 deploy first, so every namespace and PVC exists).
#
#   restore-all.sh [target] [archive|latest]   (target ignored)
#
# Stops:   every workload that mounts a volume in the archive, and every app
#          that uses one of the databases, then the Postgres.
# Changes: every volume in the archive whose PVC exists, then every database,
#          as restore-volume and restore-database do, into one restore
#          folder. A volume without a PVC is left out, with a warning. The
#          k3s datastore is not restored (see docs/guides/backup.md).
# Undo:    restore-rollback; restore-cleanup removes the kept copy.
# Run by "34 - Forge - Restore" through scripts/run-remote.sh.
# =============================================================================
set -euo pipefail

borg_env
ARCHIVE="$(borg_archive "${2:-latest}" forge)"
restore_dir
archive_contents
mapfile -t DATABASES < <(forge_archive_databases)
VOLUMES=()
while IFS= read -r volume; do
  [[ -n "$volume" ]] || continue
  if [[ " ${FORGE_DATABASE_PVCS[*]} " == *" ${volume#*/} "* ]]; then continue; fi
  if [[ -z "$(_pvc_host_path "${volume%%/*}" "${volume#*/}")" ]]; then
    warn "$volume: no such PVC on Forge, left out"
    summary "$volume: no such PVC on Forge, left out"
    continue
  fi
  VOLUMES+=("$volume")
done < <(forge_archive_volumes)
summary "archive $ARCHIVE: everything (${#VOLUMES[@]} volumes, databases ${DATABASES[*]:-none}), restore folder $WORK"

# Everything that stops, worked out before anything does.
STOP=()
for volume in "${VOLUMES[@]}"; do
  while IFS= read -r workload; do
    [[ -n "$workload" ]] && STOP+=("${volume%%/*} $workload")
  done <<< "$(pvc_workloads "${volume%%/*}" "${volume#*/}")"
done
for db in "${DATABASES[@]}"; do
  forge_database "$db"
  pvc_host_path "$PG_NS" "$PG_DEPLOY" >/dev/null
  while IFS= read -r workload; do
    [[ -n "$workload" ]] && STOP+=("$PG_NS $workload")
  done <<< "$(forge_database_apps "$db")"
done

on_exit forge_failed_hint
for entry in "${STOP[@]}"; do scale_down "${entry%% *}" "${entry#* }"; done
for volume in "${VOLUMES[@]}"; do forge_restore_volume "$volume"; done
for db in "${DATABASES[@]}"; do forge_restore_database "$db"; done
scale_up
summary "done: check Forge; undo with restore-rollback, then remove the kept copy with restore-cleanup"
