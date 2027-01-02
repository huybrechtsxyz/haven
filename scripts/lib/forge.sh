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
# The monthly repository check's log (cron and 35 check-repo; common.sh).
CHECK_LOG="$LOG_DIR/haven-borg-check-forge.log"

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

# ---------------------------------------------------------------------------
# Restore test (34 restore-test, Plan B step 33): after restore_dir and
# archive_contents. Throwaway copies only: the live pods and folders are
# read, never scaled down or changed.
# ---------------------------------------------------------------------------

# _rt_key_query TARGET: the rows that show a database holds its data.
_rt_key_query() {
  case "$1" in
    immich) echo 'select count(*) from asset' ;;
    nextcloud) echo 'select count(*) from oc_filecache' ;;
    firefly) echo 'select count(*) from transaction_journals' ;;
  esac
}
_rt_key_name() {
  case "$1" in
    immich) echo assets ;;
    nextcloud) echo "file-cache rows" ;;
    firefly) echo transactions ;;
  esac
}

# forge_rt_pod_spec POD: the live Postgres deployment's pod template as a bare
# pod named POD: new labels (no Service selects it), restartPolicy Never, and
# every PersistentVolumeClaim volume replaced by an emptyDir (the live data
# folder is never mounted). Same image, arguments and credentials secret.
forge_rt_pod_spec() {
  kubectl get "deployment/$PG_DEPLOY" -n "$PG_NS" -o json | jq --arg name "$1" --arg ns "$PG_NS" '
    {apiVersion: "v1", kind: "Pod",
     metadata: {name: $name, namespace: $ns,
                labels: {"app.kubernetes.io/name": "haven-restore-test", "haven.restore-test": $name}},
     spec: (.spec.template.spec
            | .restartPolicy = "Never"
            | .volumes = [(.volumes // [])[] | if .persistentVolumeClaim then {name: .name, emptyDir: {}} else . end])}'
}

_rt_pod_sql() {
  kubectl exec -n "$PG_NS" "$1" -- psql -U "$PG_USER" -d "$PG_USER" -tAc "$2" \
    </dev/null 2>/dev/null || echo '?'
}

# forge_test_database TARGET: the archive's dump streamed from Borg into a
# throwaway copy of the database's Postgres pod (restore-test-TARGET, in the
# same namespace, deleted afterwards and on exit): the two expected ERROR
# lines, the tables, and the key rows against the live database.
forge_test_database() {
  local target="$1" dump pod errors tables count live_count ready=0 _
  forge_database "$target"
  dump="$H/$(forge_database_dump "$target")"
  if ! in_archive "$dump"; then
    rt_fail "$target: no dump in $ARCHIVE"
    return 0
  fi
  pod="restore-test-$target"
  kubectl delete pod "$pod" -n "$PG_NS" --ignore-not-found --wait=true >/dev/null 2>&1 || true
  on_exit "kubectl delete pod $pod -n $PG_NS --ignore-not-found --wait=false >/dev/null 2>&1"
  forge_rt_pod_spec "$pod" > "$WORK/$pod.json"
  log "$target: a throwaway Postgres pod ($PG_NS/$pod)"
  kubectl apply -f "$WORK/$pod.json" >/dev/null
  for _ in $(seq 1 120); do
    if kubectl logs -n "$PG_NS" "pod/$pod" 2>/dev/null | grep -q 'PostgreSQL init process complete' &&
       kubectl exec -n "$PG_NS" "$pod" -- pg_isready -U "$PG_USER" >/dev/null 2>&1; then
      ready=1
      break
    fi
    sleep "${HAVEN_WAIT_SECONDS:-5}"
  done
  if [[ $ready -eq 0 ]]; then
    kubectl describe pod "$pod" -n "$PG_NS" 2>&1 | tail -n 20 || true
    kubectl delete pod "$pod" -n "$PG_NS" --ignore-not-found --wait=true >/dev/null 2>&1 || true
    rt_fail "$target: the throwaway Postgres did not start"
    return 0
  fi
  log "$target: loading the dump, streamed from Borg"
  set +e
  borg_stream "$dump" |
    kubectl exec -i -n "$PG_NS" "$pod" -- psql -U "$PG_USER" -d postgres -q \
    > "$WORK/$target-test.log" 2>&1
  local rc=("${PIPESTATUS[@]}")
  set -e
  errors="$(grep -c 'ERROR' "$WORK/$target-test.log" || true)"
  tables="$(_rt_pod_sql "$pod" "select count(*) from information_schema.tables where table_schema = 'public'")"
  count="$(_rt_pod_sql "$pod" "$(_rt_key_query "$target")")"
  live_count="$(_forge_sql "$(_rt_key_query "$target")")"
  kubectl delete pod "$pod" -n "$PG_NS" --ignore-not-found --wait=true >/dev/null 2>&1 || true
  if [[ "${rc[0]}" -ne 0 ]]; then
    rt_fail "$target: could not read the dump from $ARCHIVE (borg exit ${rc[0]})"
  elif [[ "$errors" != "2" ]]; then
    grep 'ERROR' "$WORK/$target-test.log" | head -n 20 || true
    rt_fail "$target: $errors ERROR lines while loading (2 expected)"
  elif ! rt_count "$tables"; then
    rt_fail "$target: $tables tables in the restored database"
  elif [[ "$count" == "0" && "$live_count" == "0" ]]; then
    # An empty database restores empty (Firefly before its first import).
    rt_ok "$target: dump loaded, 2 ERROR lines (expected), $tables tables, 0 $(_rt_key_name "$target") (live 0: empty, as live)"
  elif ! rt_count "$count"; then
    rt_fail "$target: $tables tables, $count $(_rt_key_name "$target") in the restored database (live $live_count)"
  else
    rt_ok "$target: dump loaded, 2 ERROR lines (expected), $tables tables, $count $(_rt_key_name "$target") (live $live_count)"
  fi
}

# forge_test_datastore: the archive's k3s datastore copy (state.db),
# extracted to the restore folder (removed on exit): integrity_check and
# its rows.
forge_test_datastore() {
  local db="$H/var/backup/forge/datastore/state.db" integrity rows
  if ! in_archive "$db"; then
    rt_fail "k3s datastore: no state.db in $ARCHIVE"
    return 0
  fi
  extract "$db"
  integrity="$(sqlite3 "$EXTRACT$db" 'PRAGMA integrity_check' 2>&1 | head -n 5 || true)"
  rows="$(sqlite3 "$EXTRACT$db" 'select count(*) from kine' 2>/dev/null || echo '?')"
  rm -f "$EXTRACT$db"
  if [[ "$integrity" != "ok" ]]; then
    rt_fail "k3s datastore: integrity_check says: $integrity"
  elif ! rt_count "$rows"; then
    rt_fail "k3s datastore: $rows rows in kine"
  else
    rt_ok "k3s datastore: integrity ok, $rows rows"
  fi
}

# ---------------------------------------------------------------------------
# Operations (x6): Immich after a Postgres upgrade
# ---------------------------------------------------------------------------

IMMICH_NS="immich"
IMMICH_PG_MAJOR="19"

_immich_sql() { kubectl exec -n "$IMMICH_NS" deploy/immich-postgres -- psql -U immich -d immich -Atc "$1"; }

# immich_check: the immich pods and events, Postgres (version, data folder,
# extensions, invalid indexes, the vector indexes and row counts), the
# folders on its volume, and the log lines about the upgrade, the reindex
# and the schema check. Returns 1 when a deployment is not ready, Postgres
# is not $IMMICH_PG_MAJOR, vchord or clip_index / face_index is missing, or
# an index is invalid. Each check tests its own result: a caller's
# "immich_check || die" turns set -e off in here.
immich_check() {
  local ns="$IMMICH_NS" bad=0 name ready want version exts invalid idx def t dir assets
  section "pods ($ns)"
  kubectl get pods -n "$ns" -o wide || true
  section "deployments and images"
  kubectl get deployments -n "$ns" --no-headers \
    -o custom-columns='NAME:.metadata.name,READY:.status.readyReplicas,WANT:.spec.replicas,IMAGE:.spec.template.spec.containers[*].image' || true
  while read -r name ready want; do
    [[ -n "$name" ]] || continue
    if [[ "${ready:-0}" != "$want" ]]; then
      echo "::error::deployment $name: $ready of $want ready"
      summary "immich: deployment $name has $ready of $want ready"
      bad=1
    fi
  done < <(kubectl get deployments -n "$ns" --no-headers \
    -o custom-columns='NAME:.metadata.name,READY:.status.readyReplicas,WANT:.spec.replicas' | sed 's/<none>/0/g')
  section "recent events ($ns)"
  kubectl get events -n "$ns" --sort-by=.lastTimestamp | tail -n 20 || true

  version="$(_immich_sql 'SHOW server_version' || echo '?')"
  section "Postgres $version, data directory $(_immich_sql 'SHOW data_directory' || echo '?')"
  if [[ "$(_immich_sql 'SHOW server_version_num' || true)" != "$IMMICH_PG_MAJOR"* ]]; then
    echo "::error::Postgres is not $IMMICH_PG_MAJOR ($version)"
    summary "immich: Postgres is $version, not $IMMICH_PG_MAJOR"
    bad=1
  fi
  section "extensions"
  exts="$(_immich_sql "SELECT extname || ' ' || extversion FROM pg_extension ORDER BY 1" || true)"
  echo "$exts"
  # The upgrade image drops vchord; the Immich server creates it again when
  # it starts (immich-restart).
  if ! grep -q '^vchord ' <<< "$exts"; then
    echo "::error::extension vchord is missing: restart the Immich server (immich-restart)"
    summary "immich: extension vchord is missing (immich-restart)"
    bad=1
  fi
  section "invalid indexes (expected: none)"
  invalid="$(_immich_sql 'SELECT indexrelid::regclass FROM pg_index WHERE NOT indisvalid' | tr '\n' ' ' | sed 's/ $//' || true)"
  if [[ -n "$invalid" ]]; then
    echo "::error::invalid indexes: $invalid"
    summary "immich: invalid indexes: $invalid"
    bad=1
  else
    echo "(none)"
  fi
  section "vector indexes and row counts"
  for idx in clip_index face_index; do
    def="$(_immich_sql "SELECT indexdef FROM pg_indexes WHERE indexname = '$idx'" || true)"
    if [[ -n "$def" ]]; then
      echo "$idx: $def"
    else
      echo "::error::index $idx is missing: restart the Immich server (immich-restart)"
      summary "immich: index $idx is missing (immich-restart)"
      bad=1
    fi
  done
  for t in asset smart_search face_search; do
    echo "$t: $(_immich_sql "SELECT count(*) FROM $t" 2>&1 || true)"
  done
  assets="$(_immich_sql 'SELECT count(*) FROM asset' 2>/dev/null || echo '?')"

  dir="$(_pvc_host_path "$ns" immich-postgres)"
  if [[ -n "$dir" ]]; then
    section "volume immich-postgres: $dir"
    ls -la --time-style=full-iso "$dir" || true
    du -sh "$dir"/* 2>/dev/null || true
    df -h "$dir" || true
  fi
  _immich_logs immich-postgres 'upgrad|pg_upgrade|major|ready to accept|fatal|error|panic'
  _immich_logs immich-server 'reindex|drift|migration|immich server is listening|error|fatal'
  if [[ $bad -eq 0 ]]; then
    summary "immich: deployments ready, Postgres $version, vchord installed, clip_index and face_index present, no invalid indexes, $assets assets"
  fi
  return "$bad"
}

_immich_logs() {
  local what="$1" pattern="$2"
  section "logs: $what (matching lines)"
  kubectl logs -n "$IMMICH_NS" "deploy/$what" --tail=-1 2>&1 | grep -iE "$pattern" | tail -n 40 || echo "(no matching lines)"
  if kubectl logs -n "$IMMICH_NS" "deploy/$what" --previous --tail=1 >/dev/null 2>&1; then
    echo "--- previous container"
    kubectl logs -n "$IMMICH_NS" "deploy/$what" --previous --tail=-1 2>&1 | grep -iE "$pattern" | tail -n 40 || true
  fi
}

# jellyfin_dir: the host folder of Jellyfin's jellyfin-config volume.
jellyfin_dir() { pvc_host_path media jellyfin-config; }

# nextcloud_occ COMMAND...: php occ COMMAND in the Nextcloud container, with
# summary lines: files:scan's table (Folders, Files, ..., Errors) and every
# line that starts with how many entries a cleanup deleted. Dies when occ
# fails.
nextcloud_occ() {
  local occ_out occ_rc=0
  occ_out="$(mktemp)"
  log "nextcloud: occ $*"
  kubectl exec -n documents deploy/nextcloud -c nextcloud -- php occ "$@" 2>&1 | tee "$occ_out" || occ_rc=${PIPESTATUS[0]}
  awk -F'|' -v cmd="$1" '
    header == "" && /Folders/ { header = $0; next }
    header != "" && $2 ~ /[0-9]/ {
      n = split(header, h, "|"); s = ""
      for (i = 2; i < n; i++) {
        gsub(/^ +| +$/, "", h[i]); v = $i; gsub(/^ +| +$/, "", v)
        s = s (s == "" ? "" : ", ") h[i] " " v
      }
      print "[summary] nextcloud " cmd ": " s; header = ""
    }' "$occ_out"
  grep -iE '^[0-9]+ .*(deleted|removed)' "$occ_out" | sed "s/^/[summary] nextcloud $1: /" || true
  rm -f "$occ_out"
  [[ $occ_rc -eq 0 ]] || die "occ $* failed (exit $occ_rc)"
}

# ---------------------------------------------------------------------------
# Operations (x6): the Firefly import
# ---------------------------------------------------------------------------

FIREFLY_NS="finance"
# The nightly import (services/forge/firefly-importer, files/auto-import.sh).
FIREFLY_CRONJOB="firefly-importer-auto-import"
# The haven-data folder it imports from (HAVEN_MNT moves /mnt for the tests).
FIREFLY_IMPORT_DIR="${HAVEN_MNT:-/mnt}/haven-data-docs/import/firefly"
# The importer's full output of every 36 run: it can hold descriptions and
# amounts, so it stays on Forge (root only) and out of the public log.
FIREFLY_IMPORT_LOG="$LOG_DIR/haven-firefly-import.log"
