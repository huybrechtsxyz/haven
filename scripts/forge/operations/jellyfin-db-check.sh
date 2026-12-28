#!/usr/bin/env bash
# =============================================================================
# Forge: Jellyfin's database, checked.
#
#   jellyfin-db-check.sh   (no arguments)
#
# The pods and recent events of the media namespace, the files in the
# jellyfin-config volume's data/ folder (jellyfin.db with its -wal and
# -shm, and the db-replaced-* folders jellyfin-db-recreate keeps), free
# space, kernel I/O errors, and PRAGMA quick_check on a copy of the
# database (the copy is deleted; the live file is never opened). Then the
# tail of the pod's logs. Fails when quick_check does not answer "ok".
# Added for the 2026-12-26 12.4 upgrade, where the database went
# "malformed".
#
# Stops nothing, changes nothing. Run by "36 - Forge - Operations"
# (.github/workflows/forge-operations.yml) through scripts/run-remote.sh.
# =============================================================================
set -euo pipefail

DIR="$(jellyfin_dir)"
[[ -d "$DIR/data" ]] || die "$DIR/data not found"

section "pods (media)"
kubectl get pods -n media -o wide
section "recent events (media)"
kubectl get events -n media --sort-by=.lastTimestamp | tail -n 25 || true
section "volume jellyfin-config: $DIR/data"
ls -la --time-style=full-iso "$DIR/data"
section "free space"
df -h "$DIR"
section "kernel I/O errors (last 20)"
dmesg -T 2>/dev/null | grep -iE 'i/o error|ext4-fs error|blk_update_request|buffer i/o' | tail -n 20 || true
echo "(end)"

shopt -s nullglob
KEPT=("$DIR"/data/db-replaced-*)
shopt -u nullglob
if [[ ${#KEPT[@]} -gt 0 ]]; then
  summary "jellyfin: ${#KEPT[@]} db-replaced-* folders kept ($(du -sch "${KEPT[@]}" | tail -n 1 | cut -f1)); jellyfin-db-replaced-cleanup deletes them"
fi

TMP="$(mktemp -d)"
on_exit 'rm -rf "$TMP"'
for f in jellyfin.db jellyfin.db-wal jellyfin.db-shm; do
  if [[ -f "$DIR/data/$f" ]]; then cp -p "$DIR/data/$f" "$TMP/"; fi
done
[[ -f "$TMP/jellyfin.db" ]] || die "no $DIR/data/jellyfin.db"
section "PRAGMA quick_check on a copy (with its -wal, when there is one)"
RESULT="$(python3 - "$TMP/jellyfin.db" <<'PY'
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
print("\n".join(r[0] for r in con.execute("PRAGMA quick_check").fetchall()))
PY
)" || RESULT="python3/sqlite3 failed"
echo "$RESULT" | head -n 50

POD="$(kubectl get pods -n media -l app.kubernetes.io/name=jellyfin -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)"
if [[ -n "$POD" ]]; then
  section "logs: $POD / install-sso-plugin"
  kubectl logs -n media "$POD" -c install-sso-plugin --tail=20 || true
  section "logs: $POD / jellyfin (last 60)"
  kubectl logs -n media "$POD" -c jellyfin --tail=60 || true
else
  echo "(no pod with label app.kubernetes.io/name=jellyfin)"
fi

SIZE="$(du -h "$DIR/data/jellyfin.db" | cut -f1)"
[[ "$RESULT" == "ok" ]] || { summary "jellyfin: quick_check did not report ok (jellyfin.db $SIZE)"; die "quick_check did not report ok: see above"; }
summary "jellyfin: quick_check ok (jellyfin.db $SIZE)"
