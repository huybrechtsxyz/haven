#!/usr/bin/env bash
# =============================================================================
# Forge: rebuild every index of the Nextcloud and Firefly databases.
#
#   postgres-reindex.sh   (no arguments)
#
# reindexdb --all --concurrently in nextcloud-postgres, then in
# firefly-postgres; fails when one fails or leaves an invalid index. Run it
# after a PostgreSQL minor update whose release notes ask for a REINDEX (as
# 16.16 did). Immich's database is left out: it runs its own image
# (VectorChord) and is not on that update path. Authentik's database is on
# Hearth: "26 - Hearth - Operations" has the same action.
#
# Stops nothing: the apps keep running. Changes: the indexes, rebuilt; the
# data stays as it is. Undo: nothing to undo; when an index is left invalid,
# run it again.
#
# Run by "36 - Forge - Operations" (.github/workflows/forge-operations.yml)
# through scripts/run-remote.sh.
# =============================================================================
set -euo pipefail

RC=0
postgres_reindex nextcloud nextcloud kubectl exec -n documents deploy/nextcloud-postgres -- || RC=1
postgres_reindex firefly firefly kubectl exec -n finance deploy/firefly-postgres -- || RC=1
[[ $RC -eq 0 ]] || die "a reindex failed or left an invalid index (see above); run postgres-reindex again"
