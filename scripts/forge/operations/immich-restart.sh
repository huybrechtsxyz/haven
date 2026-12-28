#!/usr/bin/env bash
# =============================================================================
# Forge: restart the Immich server, wait for its vector indexes, check.
#
#   immich-restart.sh   (no arguments)
#
# Restarts deployment/immich-server and waits for the rollout, then up to 10
# minutes for clip_index and face_index, then runs the immich-check checks.
# Needed after a Postgres major upgrade: the upgrade drops vchord and the
# vector indexes, and the server recreates them only when it starts.
#
# Stops: the Immich server, for a short outage. Changes: vchord and the
# vector indexes, when they were missing. Undo: nothing to undo.
#
# Run by "36 - Forge - Operations" (.github/workflows/forge-operations.yml)
# through scripts/run-remote.sh.
# =============================================================================
set -euo pipefail

log "restarting deployment/immich-server"
kubectl rollout restart deployment/immich-server -n "$IMMICH_NS"
kubectl rollout status deployment/immich-server -n "$IMMICH_NS" --timeout=600s

section "waiting for clip_index and face_index (up to 10 minutes)"
FOUND=false
for i in $(seq 1 60); do
  N="$(_immich_sql "SELECT count(*) FROM pg_indexes WHERE indexname IN ('clip_index','face_index')" || echo 0)"
  if [[ "$N" == "2" ]]; then
    summary "immich: server restarted; both vector indexes present after about $((i * 10)) s"
    FOUND=true
    break
  fi
  sleep "${HAVEN_WAIT_SECONDS:-10}"
done
$FOUND || warn "the indexes did not appear within 10 minutes: see the check below"

immich_check || die "immich: see the errors above"
