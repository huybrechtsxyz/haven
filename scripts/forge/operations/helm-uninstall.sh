#!/usr/bin/env bash
# =============================================================================
# Forge: remove a retired app's Helm release and what it leaves behind.
#
#   helm-uninstall.sh --check <namespace>/<release>   the input checks only
#   helm-uninstall.sh <namespace>/<release>           the uninstall
#
# Runs on the GitHub runner, not on Forge: Helm and kubectl over the k3s API
# tunnel (KUBECONFIG), as "33 - Forge - Deploy" does. strata deploys what is
# configured; it does not remove what is no longer listed, so retiring an
# app is two steps: delete its module from config/forge (and its namespace
# document's list), merge, then run this. First used for RPGKeeper
# (2026-12-24, see docs/history.md).
#
# --check (before SSH opens) refuses a bad name, kube-system (k3s's own
# Traefik and CoreDNS charts) and a release that is still a strata module
# (the next deploy would reinstall it). The uninstall:
#   1. shows the release and every object it labels or owns;
#   2. notes what Helm leaves behind: PVCs labelled with the release
#      (StatefulSet volume templates) and the TLS secrets cert-manager made
#      for its Ingresses;
#   3. helm uninstall, then deletes those leftovers;
#   4. shows the namespace; fails when the release or a labelled object
#      remains.
#
# Stops and deletes: the app, its volumes (their data) and TLS secrets.
# Undo: none here; restore the volumes from Borg with "34 - Forge - Restore"
# after deploying the module again. Run by "36 - Forge - Operations"
# (.github/workflows/forge-operations.yml); needs confirm = helm-uninstall.
# =============================================================================
set -euo pipefail

# shellcheck disable=SC2034 # read by common.sh (log)
HAVEN_SERVER=forge HAVEN_ACTION=helm-uninstall
# shellcheck source=../../lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../../lib/common.sh"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
MODULES="${HAVEN_MODULES_DIR:-$ROOT/config/forge/modules}"

CHECK=false
if [[ "${1:-}" == "--check" ]]; then
  CHECK=true
  shift
fi
TARGET="${1:-}"
DNS='^[a-z0-9]([-a-z0-9]*[a-z0-9])?$'
[[ "$TARGET" == */* ]] || die "helm-uninstall needs target <namespace>/<release>, e.g. games/rpgkeeper"
NS="${TARGET%%/*}" RELEASE="${TARGET#*/}"
[[ "$NS" =~ $DNS ]] || die "namespace '$NS' is not a valid namespace name"
[[ "$RELEASE" =~ $DNS ]] || die "release '$RELEASE' is not a valid Helm release name"
[[ "$NS" != "kube-system" ]] || die "kube-system holds k3s's own charts (Traefik, CoreDNS): not uninstallable here"
if grep -lE "^  name: ['\"]?${RELEASE}['\"]?[[:space:]]*$" "$MODULES"/*.yaml; then
  die "'$RELEASE' is still a strata module (file above): the next deploy would reinstall it; remove the module first"
fi
if $CHECK; then
  echo "OK: will uninstall release '$RELEASE' in namespace '$NS'."
  exit 0
fi

: "${KUBECONFIG:?KUBECONFIG is not set (the k3s API tunnel)}"
KINDS=deployment,statefulset,daemonset,replicaset,pod,service,ingress,configmap,secret,pvc,certificate,job,cronjob

# Objects Helm owns (annotation) or that carry the release's label.
labelled() {
  kubectl get "$KINDS" -n "$NS" -o json | jq -r --arg r "$RELEASE" '
    .items[]
    | select(.metadata.annotations["meta.helm.sh/release-name"] == $r
             or .metadata.labels["app.kubernetes.io/instance"] == $r
             or .metadata.labels["release"] == $r)
    | "\(.kind | ascii_downcase)/\(.metadata.name)"'
}

section "before"
helm list -n "$NS"
helm status "$RELEASE" -n "$NS" >/dev/null 2>&1 || die "no Helm release '$RELEASE' in namespace '$NS'"
section "objects of release $RELEASE"
labelled

# Leftovers Helm does not delete.
PVCS="$(kubectl get pvc -n "$NS" -o json | jq -r --arg r "$RELEASE" '
  .items[]
  | select(.metadata.labels["app.kubernetes.io/instance"] == $r
           or .metadata.labels["release"] == $r
           or .metadata.annotations["meta.helm.sh/release-name"] == $r)
  | "pvc/\(.metadata.name)"')"
TLS="$(kubectl get ingress -n "$NS" -o json | jq -r --arg r "$RELEASE" '
  .items[]
  | select(.metadata.annotations["meta.helm.sh/release-name"] == $r)
  | .spec.tls[]?.secretName // empty
  | "secret/\(.)"' | sort -u)"

section "helm uninstall $RELEASE -n $NS"
helm uninstall "$RELEASE" -n "$NS" --wait --timeout 5m
summary "$NS/$RELEASE: Helm release uninstalled"

LEFT="$(printf '%s\n%s\n' "$PVCS" "$TLS" | sed '/^$/d' | sort -u)"
if [[ -n "$LEFT" ]]; then
  section "deleting what Helm left (volumes, TLS secrets)"
  echo "$LEFT"
  echo "$LEFT" | xargs kubectl delete -n "$NS" --ignore-not-found --wait=true --timeout=5m
  summary "$NS/$RELEASE: deleted $(echo "$LEFT" | tr '\n' ' ' | sed 's/ $//')"
fi

section "after"
helm list -n "$NS"
kubectl get pods,pvc,ingress -n "$NS"
REST="$(labelled)"
if helm status "$RELEASE" -n "$NS" >/dev/null 2>&1 || [[ -n "$REST" ]]; then
  echo "$REST"
  die "release '$RELEASE' or some of its objects are still present (above)"
fi
OTHER="$(kubectl get "$KINDS" -n "$NS" -o name | grep -E "/${RELEASE}(-|$)" || true)"
if [[ -n "$OTHER" ]]; then
  warn "objects named like '$RELEASE' remain but are not labelled with it (left alone; check by hand)"
  echo "$OTHER"
fi
summary "$NS/$RELEASE: gone; the local-path provisioner deletes the released volumes' folders"
