#!/usr/bin/env bash
# =============================================================================
# Forge: cert-manager and the certificates.
#
#   certificates.sh   (no arguments)
#
# What runs (the cert-manager deployments and their images), whether each
# ClusterIssuer is Ready, every Certificate with its Ready state, expiry and
# next renewal, and every CertificateRequest, Order or Challenge still in
# flight. Fails when an issuer or a certificate is not Ready: the baseline
# before, and the check after, each cert-manager upgrade.
#
# Stops nothing, changes nothing. Run by "36 - Forge - Operations"
# (.github/workflows/forge-operations.yml) through scripts/run-remote.sh.
# =============================================================================
set -euo pipefail

READY='{.status.conditions[?(@.type=="Ready")].status}'

section "cert-manager deployments"
kubectl get deployments -A --no-headers \
  -o custom-columns='NS:.metadata.namespace,NAME:.metadata.name,READY:.status.readyReplicas,IMAGE:.spec.template.spec.containers[*].image' \
  | grep -i 'cert-manager' || echo "(none found)"
section "ClusterIssuers"
kubectl get clusterissuers \
  -o custom-columns="NAME:.metadata.name,READY:.status.conditions[?(@.type==\"Ready\")].status,MESSAGE:.status.conditions[?(@.type==\"Ready\")].message"
section "Certificates"
kubectl get certificates -A \
  -o custom-columns="NS:.metadata.namespace,NAME:.metadata.name,READY:.status.conditions[?(@.type==\"Ready\")].status,NOT_AFTER:.status.notAfter,RENEWAL:.status.renewalTime,SECRET:.spec.secretName"
# Only what is still open: cert-manager keeps finished requests and orders
# as history (one per certificate from v1.18).
section "in flight (CertificateRequests not Ready, Orders not valid, Challenges)"
kubectl get certificaterequests -A --no-headers \
  -o custom-columns="NS:.metadata.namespace,NAME:.metadata.name,READY:.status.conditions[?(@.type==\"Ready\")].status,REASON:.status.conditions[?(@.type==\"Ready\")].reason" \
  | awk '$3 != "True"' || true
kubectl get orders -A --no-headers \
  -o custom-columns='NS:.metadata.namespace,NAME:.metadata.name,STATE:.status.state,REASON:.status.reason' \
  | awk '$3 != "valid"' || true
kubectl get challenges -A --no-headers \
  -o custom-columns='NS:.metadata.namespace,NAME:.metadata.name,STATE:.status.state,DOMAIN:.spec.dnsName,REASON:.status.reason' || true
echo "(end; empty means nothing open)"

ISSUERS=0 CERTS=0 BAD=0
for name in $(kubectl get clusterissuers -o jsonpath='{.items[*].metadata.name}'); do
  ISSUERS=$((ISSUERS + 1))
  if [[ "$(kubectl get clusterissuer "$name" -o jsonpath="$READY")" != "True" ]]; then
    echo "::error::ClusterIssuer $name is not Ready"
    summary "ClusterIssuer $name is not Ready"
    BAD=$((BAD + 1))
  fi
done
while read -r ns name; do
  [[ -n "$name" ]] || continue
  CERTS=$((CERTS + 1))
  if [[ "$(kubectl get certificate -n "$ns" "$name" -o jsonpath="$READY")" != "True" ]]; then
    echo "::error::Certificate $ns/$name is not Ready"
    summary "Certificate $ns/$name is not Ready"
    BAD=$((BAD + 1))
  fi
done < <(kubectl get certificates -A --no-headers -o custom-columns='NS:.metadata.namespace,NAME:.metadata.name')
NEXT="$(kubectl get certificates -A --no-headers \
  -o custom-columns='NS:.metadata.namespace,NAME:.metadata.name,NOT_AFTER:.status.notAfter' | sort -k3 | head -n 1)"
[[ -z "$NEXT" ]] || summary "first to expire: $(awk '{print $1 "/" $2 " on " $3}' <<< "$NEXT")"
[[ $BAD -eq 0 ]] || die "$BAD of $ISSUERS ClusterIssuers and $CERTS Certificates are not Ready"
summary "$ISSUERS ClusterIssuers and $CERTS Certificates, all Ready"
