#!/usr/bin/env bash
# =============================================================================
# Forge: test that a Borg archive restores (Plan B step 33).
#
#   restore-test.sh [-] [archive|latest]
#
# Stops:   nothing: no workload is scaled down.
# Changes: nothing live. Per database (immich, nextcloud, firefly, one after
#          the other) a throwaway pod restore-test-<database> in the
#          database's namespace: a copy of the live Postgres pod template
#          with new labels (no Service selects it) and an emptyDir instead of
#          its volume; the dump goes straight from Borg into it; deleted
#          afterwards, and when the script ends (also after a failure). The
#          k3s datastore copy goes into a restore folder (0700, removed when
#          the script ends); the PVC tars are read from Borg through tar t.
# Checks:  each dump loads with the two expected ERROR lines and has tables
#          and rows (assets, file-cache rows, transactions; the live counts
#          next to them, a day's difference is normal); state.db passes
#          integrity_check; every PVC tar reads and is not empty. Fails when
#          a check fails.
# Undo:    nothing to undo.
# Run by "34 - Forge - Restore" (by hand, and quarterly from main) through
# scripts/run-remote.sh.
# =============================================================================
set -euo pipefail

borg_env
ARCHIVE="$(borg_archive "${2:-latest}" forge)"
restore_dir
archive_contents
summary "restore test of $ARCHIVE into throwaway copies"

for db in "${FORGE_DATABASES[@]}"; do
  section "database $db"
  forge_test_database "$db"
done
section "k3s datastore"
forge_test_datastore
section "PVC tars"
rt_tars "$FORGE_PVC_DIR"
rt_result
