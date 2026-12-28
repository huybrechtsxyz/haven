# shellcheck shell=bash disable=SC2034 # variables for the scripts that source this file
# =============================================================================
# Forge helpers (single-node k3s). Loaded after common.sh by
# scripts/run-remote.sh; see common.sh.
#
# Restore targets, the names "34 - Forge - Restore" takes:
#
#   database  immich      namespace immich,    deploy/immich-postgres
#             nextcloud   namespace documents, deploy/nextcloud-postgres
#             firefly     namespace finance,   deploy/firefly-postgres
#             each dumped nightly (pg_dumpall) to
#             var/backup/forge/postgres/<deployment>.sql; the PVC has the
#             deployment's name
#   volume    <namespace>/<pvc>, any local-path PVC except the three Postgres
#             ones, tarred nightly to var/backup/forge/pvc/<namespace>_<pvc>.tar
#             (.tar.gz before 2026-12-27)
# =============================================================================

# k3s installs kubectl in /usr/local/bin. Appended, not put first: the
# caller's PATH wins, so the tests' stand-ins are used and not a real
# kubectl (the GitHub runner has one in /usr/local/bin).
export PATH="$PATH:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
export KUBECONFIG="${KUBECONFIG:-/etc/rancher/k3s/k3s.yaml}"

FORGE_DUMP_DIR="var/backup/forge/postgres"
FORGE_PVC_DIR="var/backup/forge/pvc"
FORGE_DATABASES=(immich nextcloud firefly)

# The nightly backup's log (cron and 35 backup append to it; common.sh).
BACKUP_LOG="$LOG_DIR/haven-backup-forge.log"

# forge_database TARGET: sets PG_NS, PG_DEPLOY, PG_USER for a database
# target (the same table as backup.sh's PG_TARGETS).
forge_database() {
  case "$1" in
    immich) PG_NS=immich PG_DEPLOY=immich-postgres PG_USER=immich ;;
    nextcloud) PG_NS=documents PG_DEPLOY=nextcloud-postgres PG_USER=nextcloud ;;
    firefly) PG_NS=finance PG_DEPLOY=firefly-postgres PG_USER=firefly ;;
    *) die "unknown Forge database '$1' (databases: ${FORGE_DATABASES[*]})" ;;
  esac
}

# forge_target_kind TARGET: database for the three databases, volume for
# <namespace>/<pvc>.
forge_target_kind() {
  case "$1" in
    immich|nextcloud|firefly) echo database ;;
    */*) echo volume ;;
    *) die "unknown Forge target '$1' (databases: ${FORGE_DATABASES[*]}; volumes: <namespace>/<pvc>)" ;;
  esac
}

# forge_database_dump TARGET: the database's nightly dump, relative to $H.
forge_database_dump() {
  forge_database "$1"
  echo "$FORGE_DUMP_DIR/$PG_DEPLOY.sql"
}

# pvc_host_path NAMESPACE PVC: the PVC's folder on the node; dies when the
# PVC has no local-path volume. _pvc_host_path prints nothing instead.
_pvc_host_path() {
  kubectl get pv -o json | jq -r --arg ns "$1" --arg pvc "$2" '
    .items[] | select(.spec.claimRef.namespace == $ns and .spec.claimRef.name == $pvc)
    | (.spec.hostPath.path // .spec.local.path // empty)' | head -n 1
}
pvc_host_path() {
  local path
  path="$(_pvc_host_path "$1" "$2")"
  [[ -n "$path" ]] || die "no local-path volume for PVC $1/$2"
  echo "$path"
}

# pvc_workloads NAMESPACE PVC: the deployments and statefulsets that mount the
# PVC, as kind/name, one per line.
pvc_workloads() {
  kubectl get deployment,statefulset -n "$1" -o json | jq -r --arg pvc "$2" '
    .items[] | select(any(.spec.template.spec.volumes[]?; .persistentVolumeClaim.claimName == $pvc))
    | "\(.kind | ascii_downcase)/\(.metadata.name)"'
}

# forge_database_apps TARGET: the deployments and statefulsets in the
# database's namespace, other than the Postgres itself, whose pod template
# names the database service (DB_HOSTNAME, POSTGRES_HOST, DB_HOST), as
# kind/name, one per line: what must stop while the database is replaced.
forge_database_apps() {
  forge_database "$1"
  kubectl get deployment,statefulset -n "$PG_NS" -o json | jq -r --arg db "$PG_DEPLOY" '
    .items[] | select(.metadata.name != $db) | select(.spec.template | tostring | contains($db))
    | "\(.kind | ascii_downcase)/\(.metadata.name)"'
}

# scale_down NAMESPACE KIND/NAME: records the replica count in $WORK/replicas
# (scale_up and restore-rollback read it), scales to 0 and waits until its
# pods are gone. A workload recorded already is left alone.
scale_down() {
  local ns="$1" workload="$2" replicas
  if [[ -f "$WORK/replicas" ]] && grep -q "^$ns $workload " "$WORK/replicas"; then
    return 0
  fi
  replicas="$(kubectl get "$workload" -n "$ns" -o jsonpath='{.spec.replicas}')"
  echo "$ns $workload ${replicas:-1}" >> "$WORK/replicas"
  _scale_to_zero "$ns" "$workload"
}

_scale_to_zero() {
  local ns="$1" workload="$2" selector _
  log "scaling $ns/$workload down"
  kubectl scale "$workload" -n "$ns" --replicas=0
  selector="$(kubectl get "$workload" -n "$ns" -o json |
    jq -r '.spec.selector.matchLabels | to_entries | map("\(.key)=\(.value)") | join(",")')"
  for _ in $(seq 1 60); do
    [[ -z "$(kubectl get pods -n "$ns" -l "$selector" -o name)" ]] && return 0
    sleep "${HAVEN_WAIT_SECONDS:-5}"
  done
  die "the pods of $ns/$workload did not stop"
}

# scale_up [FILE]: scales everything FILE (default $WORK/replicas) lists back
# to its recorded count, last stopped first (a database before its apps).
scale_up() {
  local file="${1:-$WORK/replicas}" ns workload replicas
  [[ -f "$file" ]] || return 0
  while read -r ns workload replicas; do
    [[ -n "$workload" ]] || continue
    log "scaling $ns/$workload up to $replicas"
    kubectl scale "$workload" -n "$ns" --replicas="$replicas"
  done < <(tac "$file")
}

# scale_down_recorded FILE: scales every workload FILE lists to 0 (for
# restore-rollback: the ones the restore stopped), without recording again.
scale_down_recorded() {
  local file="$1" ns workload replicas
  [[ -f "$file" ]] || return 0
  while read -r ns workload replicas; do
    [[ -n "$workload" ]] || continue
    _scale_to_zero "$ns" "$workload"
  done < "$file"
}

# ---------------------------------------------------------------------------
# Restore (after restore_dir and archive_contents; the apps are scaled down
# by the caller, which also scales them up again)
# ---------------------------------------------------------------------------

FORGE_DATABASE_PVCS=(immich-postgres nextcloud-postgres firefly-postgres)

# forge_archive_databases / forge_archive_volumes: the databases (names) and
# volumes (namespace/pvc) $ARCHIVE holds, one per line.
forge_archive_databases() {
  local db
  for db in "${FORGE_DATABASES[@]}"; do
    in_archive "$H/$(forge_database_dump "$db")" && echo "$db"
  done
  return 0
}
forge_archive_volumes() {
  sed -n "s|^${H#/}/$FORGE_PVC_DIR/\([^/]*\)\.tar\(\.gz\)\{0,1\}\$|\1|p" "$WORK/contents" |
    sed 's|_|/|' | awk '!seen[$0]++'
}

# forge_volume_file NAMESPACE/PVC: the volume's tar in $ARCHIVE (absolute),
# .tar or (archives before 2026-12-27) .tar.gz; nothing when it has neither.
forge_volume_file() {
  local base="$H/$FORGE_PVC_DIR/${1%%/*}_${1#*/}"
  if in_archive "$base.tar"; then echo "$base.tar"
  elif in_archive "$base.tar.gz"; then echo "$base.tar.gz"; fi
}

# forge_restore_volume NAMESPACE/PVC: the archive's folder in place of the
# live one (moved aside). The tar streams from Borg into a new folder, which
# then replaces the live one: nothing is untarred over live data.
forge_restore_volume() {
  local target="$1" ns pvc file path new rc
  ns="${target%%/*}" pvc="${target#*/}"
  file="$(forge_volume_file "$target")"
  if [[ -z "$file" ]]; then
    warn "$target: not in the archive, left as is"
    summary "$target: not in the archive, left as is"
    return 0
  fi
  path="$(pvc_host_path "$ns" "$pvc")"
  new="$EXTRACT/volume/${ns}_$pvc"
  mkdir -p "$new"
  log "$target: unpacking $(basename "$file") into a new folder"
  local zip=()
  [[ "$file" == *.gz ]] && zip=(-z)
  set +e
  borg_stream "$file" | tar x "${zip[@]}" -f - -C "$new"
  rc=("${PIPESTATUS[@]}")
  set -e
  [[ "${rc[0]}" -eq 0 ]] || die "$target: could not read $file from $ARCHIVE"
  [[ "${rc[1]}" -eq 0 ]] || die "$target: tar could not unpack $file"
  swap_in "$new" "$path"
  summary "$target: folder restored ($path)"
}

# forge_restore_database TARGET: the archive's dump loaded into a new, empty
# Postgres. Scales the Postgres down, moves its folder aside, starts it on
# an empty folder (the image creates the role and the database), and streams
# the dump from Borg into psql.
forge_restore_database() {
  local target="$1" dump live errors tables count
  forge_database "$target"
  dump="$H/$(forge_database_dump "$target")"
  live="$(pvc_host_path "$PG_NS" "$PG_DEPLOY")"
  scale_down "$PG_NS" "deployment/$PG_DEPLOY"
  move_aside "$live"
  mkdir -p "$live"
  chown --reference="$BEFORE$live" "$live"
  chmod --reference="$BEFORE$live" "$live"
  log "$target: starting an empty database"
  kubectl scale "deployment/$PG_DEPLOY" -n "$PG_NS" --replicas=1
  forge_postgres_wait_fresh
  log "$target: loading the dump"
  # pg_dumpall recreates the role and the database, which the new Postgres
  # already has: those two "already exists" errors are expected.
  set +e
  borg_stream "$dump" |
    kubectl exec -i -n "$PG_NS" "deploy/$PG_DEPLOY" -- psql -U "$PG_USER" -d postgres -q \
    > "$WORK/$target-load.log" 2>&1
  local rc=("${PIPESTATUS[@]}")
  set -e
  [[ "${rc[0]}" -eq 0 ]] || die "$target: could not read the dump from $ARCHIVE"
  errors="$(grep -c 'ERROR' "$WORK/$target-load.log" || true)"
  grep 'ERROR' "$WORK/$target-load.log" | head -n 20 || true
  [[ "$errors" == "2" ]] || warn "$target: $errors ERROR lines while loading (2 expected); see $WORK/$target-load.log"
  tables="$(_forge_sql "select count(*) from information_schema.tables where table_schema = 'public'")"
  case "$target" in
    immich) count="$(_forge_sql 'select count(*) from asset') assets" ;;
    nextcloud) count="$(_forge_sql 'select count(*) from oc_filecache') files in the file cache" ;;
    firefly) count="$(_forge_sql 'select count(*) from transaction_journals') transactions" ;;
  esac
  summary "$target: dump loaded into an empty database, $errors ERROR lines (2 expected), $tables tables, $count"
}

# forge_postgres_wait_fresh: waits (10 minutes at most) until the Postgres of
# PG_DEPLOY has initialised its new folder and accepts connections (during
# the first start a temporary server answers pg_isready before the real one).
forge_postgres_wait_fresh() {
  local _
  for _ in $(seq 1 120); do
    if kubectl logs -n "$PG_NS" "deploy/$PG_DEPLOY" 2>/dev/null | grep -q 'PostgreSQL init process complete' &&
       kubectl exec -n "$PG_NS" "deploy/$PG_DEPLOY" -- pg_isready -U "$PG_USER" >/dev/null 2>&1; then
      return 0
    fi
    sleep "${HAVEN_WAIT_SECONDS:-5}"
  done
  die "$PG_NS/$PG_DEPLOY did not finish starting on the empty folder"
}

_forge_sql() {
  kubectl exec -n "$PG_NS" "deploy/$PG_DEPLOY" -- psql -U "$PG_USER" -d "$PG_USER" -tAc "$1" \
    </dev/null 2>/dev/null || echo '?'
}

# forge_failed_hint: on a failed restore, says what to do. When nothing was
# moved aside yet, nothing changed: the workloads scaled down start again.
forge_failed_hint() {
  [[ "${HAVEN_RC:-0}" -eq 0 ]] && return 0
  if [[ -n "${WORK:-}" && ! -f "$WORK/moved" ]]; then
    echo "::error::the restore stopped before it changed anything: scaling the stopped workloads up again"
    scale_up
    return 0
  fi
  echo "::error::the restore stopped halfway: workloads may be scaled down and the moved-aside data is in ${WORK:-the restore folder}. Run restore-rollback to put it back."
}
