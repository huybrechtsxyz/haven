#!/usr/bin/env bash
# =============================================================================
# Forge: give Jellyfin a new, empty database.
#
#   jellyfin-db-recreate.sh   (no arguments)
#
# Stops Jellyfin, moves jellyfin.db and its -wal/-shm into
# data/db-replaced-<UTC time>/ (kept, not deleted), sets the startup wizard
# back to not completed, and starts Jellyfin, which creates an empty
# database. The wizard reset matters: with no users Jellyfin creates a
# default admin with no password, and the wizard is where it gets a name and
# password.
#
# Stops: Jellyfin. Changes: the database. Lost: users, settings held in the
# database, API keys and watch state. Kept: everything else on the volume
# (library definitions, metadata, plugins, the SSO configuration).
# Afterwards: finish the wizard at once, scan the library, mint a new API
# key and store it as JELLYFIN_API_KEY (the deploy's SSO registration uses
# it). Undo: stop Jellyfin and move the files back from db-replaced-<time>/;
# jellyfin-db-replaced-cleanup deletes those folders.
#
# Run by "36 - Forge - Operations" (.github/workflows/forge-operations.yml)
# through scripts/run-remote.sh; needs confirm = jellyfin-db-recreate.
# =============================================================================
set -euo pipefail

DIR="$(jellyfin_dir)"
[[ -f "$DIR/data/jellyfin.db" ]] || die "$DIR/data/jellyfin.db not found"
ASIDE=""

# Jellyfin stopped but the database still in place: start it again.
_jellyfin_failed() {
  [[ "${HAVEN_RC:-0}" -eq 0 ]] && return 0
  if [[ -z "$ASIDE" ]]; then
    echo "::error::Jellyfin's database is not touched: starting Jellyfin again"
    kubectl scale deployment/jellyfin -n media --replicas=1
  else
    echo "::error::Jellyfin is stopped and its old database is in $ASIDE: move the files back to data/ and scale deployment/jellyfin to 1, or finish by hand"
  fi
}
on_exit _jellyfin_failed

_scale_to_zero media deployment/jellyfin

ASIDE="$DIR/data/db-replaced-$(date -u +%Y%m%dT%H%M%SZ)"
section "moving the database to $ASIDE"
mkdir "$ASIDE"
for f in jellyfin.db jellyfin.db-wal jellyfin.db-shm; do
  if [[ -e "$DIR/data/$f" ]]; then mv -v "$DIR/data/$f" "$ASIDE/"; fi
done

SYS="$DIR/config/system.xml"
section "startup wizard ($SYS)"
if [[ -f "$SYS" ]]; then
  sed -i 's#<IsStartupWizardCompleted>true</IsStartupWizardCompleted>#<IsStartupWizardCompleted>false</IsStartupWizardCompleted>#' "$SYS"
  grep -n 'IsStartupWizardCompleted' "$SYS" || echo "(no IsStartupWizardCompleted element)"
else
  echo "(no system.xml: Jellyfin starts with the wizard)"
fi

log "starting Jellyfin"
kubectl scale deployment/jellyfin -n media --replicas=1
kubectl rollout status deployment/jellyfin -n media --timeout=300s
kubectl get pods -n media -l app.kubernetes.io/name=jellyfin -o wide
sleep "${HAVEN_WAIT_SECONDS:-20}"
POD="$(kubectl get pods -n media -l app.kubernetes.io/name=jellyfin -o jsonpath='{.items[0].metadata.name}' || true)"
if [[ -n "$POD" ]]; then
  section "logs: $POD / jellyfin (last 40)"
  kubectl logs -n media "$POD" -c jellyfin --tail=40 || true
fi
ls -la --time-style=full-iso "$DIR/data"
summary "jellyfin: new empty database; the old one is in $ASIDE"
summary "next: open https://media.huybrechts.xyz and finish the startup wizard, scan the library, mint a new API key for JELLYFIN_API_KEY"
