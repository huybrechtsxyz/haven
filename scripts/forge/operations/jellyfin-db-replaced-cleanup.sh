#!/usr/bin/env bash
# =============================================================================
# Forge: delete the old Jellyfin databases jellyfin-db-recreate kept.
#
#   jellyfin-db-replaced-cleanup.sh   (no arguments)
#
# Deletes the data/db-replaced-<UTC time>/ folders on the jellyfin-config
# volume, and nothing else: only plain folders of that name directly under
# data/ (never a link). Lists them with their sizes first and shows data/
# afterwards.
#
# Stops nothing: Jellyfin never opens those folders. Changes: deletes them.
# Undo: none; the nightly backup of the volume still holds them until prune
# drops that archive.
#
# Run by "36 - Forge - Operations" (.github/workflows/forge-operations.yml)
# through scripts/run-remote.sh; needs confirm = jellyfin-db-replaced-cleanup.
# =============================================================================
set -euo pipefail

DIR="$(jellyfin_dir)"
[[ -d "$DIR/data" ]] || die "$DIR/data not found"
section "volume jellyfin-config: $DIR"
shopt -s nullglob
FOUND=("$DIR"/data/db-replaced-*)
shopt -u nullglob
if [[ ${#FOUND[@]} -eq 0 ]]; then
  echo "no data/db-replaced-* folders: nothing to delete"
  summary "jellyfin: no db-replaced-* folders, nothing deleted"
  exit 0
fi
section "to delete"
du -sh "${FOUND[@]}"
DELETED=0
for d in "${FOUND[@]}"; do
  if [[ -d "$d" && ! -L "$d" ]]; then
    rm -rf -- "$d"
    echo "deleted $d"
    summary "jellyfin: deleted $(basename "$d")"
    DELETED=$((DELETED + 1))
  else
    warn "skipped $d (not a plain folder)"
  fi
done
section "data/ afterwards"
ls -la --time-style=full-iso "$DIR/data"
summary "jellyfin: $DELETED db-replaced-* folders deleted"
