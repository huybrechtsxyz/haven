# shellcheck shell=bash disable=SC2034 # variables for the scripts that source this file
# =============================================================================
# Forge helpers (single-node k3s). Loaded after common.sh by
# scripts/run-remote.sh; see common.sh.
#
# Restore targets, the names the x4 restore workflow offers:
#
#   database  immich      namespace immich,    deploy/immich-postgres
#             nextcloud   namespace documents, deploy/nextcloud-postgres
#             firefly     namespace finance,   deploy/firefly-postgres
#             each dumped nightly (pg_dumpall) to
#             var/backup/forge/postgres/<deployment>.sql
#   volume    <namespace>/<pvc>, any local-path PVC except the three Postgres
#             ones, tarred nightly to var/backup/forge/pvc/<namespace>_<pvc>.tar
#             (.tar.gz before 2026-12-26)
# =============================================================================

# k3s installs kubectl in /usr/local/bin. Appended, not put first: the
# caller's PATH wins, so the tests' stand-ins are used and not a real
# kubectl (the GitHub runner has one in /usr/local/bin).
export PATH="$PATH:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
export KUBECONFIG="${KUBECONFIG:-/etc/rancher/k3s/k3s.yaml}"

FORGE_DUMP_DIR="var/backup/forge/postgres"
FORGE_PVC_DIR="var/backup/forge/pvc"
FORGE_DATABASES=(immich nextcloud firefly)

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

# pvc_host_path NAMESPACE PVC: the PVC's folder on the node.
pvc_host_path() {
  local path
  path="$(kubectl get pv -o json | jq -r --arg ns "$1" --arg pvc "$2" '
    .items[] | select(.spec.claimRef.namespace == $ns and .spec.claimRef.name == $pvc)
    | (.spec.hostPath.path // .spec.local.path // empty)' | head -n 1)"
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

# scale_down NAMESPACE KIND/NAME: records the replica count in $WORK/replicas
# (scale_up reads it), scales to 0 and waits until its pods are gone.
scale_down() {
  local ns="$1" workload="$2" replicas selector _
  replicas="$(kubectl get "$workload" -n "$ns" -o jsonpath='{.spec.replicas}')"
  echo "$ns $workload ${replicas:-1}" >> "$WORK/replicas"
  kubectl scale "$workload" -n "$ns" --replicas=0
  selector="$(kubectl get "$workload" -n "$ns" -o json |
    jq -r '.spec.selector.matchLabels | to_entries | map("\(.key)=\(.value)") | join(",")')"
  for _ in $(seq 1 60); do
    [[ -z "$(kubectl get pods -n "$ns" -l "$selector" -o name)" ]] && return 0
    sleep "${HAVEN_WAIT_SECONDS:-5}"
  done
  die "the pods of $ns/$workload did not stop"
}

# scale_up: scales everything scale_down stopped back to its recorded count.
scale_up() {
  local ns workload replicas
  [[ -f "$WORK/replicas" ]] || return 0
  while read -r ns workload replicas; do
    kubectl scale "$workload" -n "$ns" --replicas="$replicas"
  done < "$WORK/replicas"
}
