#!/usr/bin/env bash
# =============================================================================
# Hearth: rebuild every index of Authentik's PostgreSQL.
#
#   postgres-reindex.sh   (no arguments)
#
# reindexdb --all --concurrently in haven-authentik-db-1, then fails when a
# database is left with an invalid index. Run it after a PostgreSQL minor
# update that asks for a REINDEX (as 16.16 did). Forge's databases have the
# same action in "36 - Forge - Operations".
#
# Stops nothing: Authentik keeps running. Changes: the indexes, rebuilt;
# the data stays as it is. Undo: nothing to undo; when an index is left
# invalid, run it again.
#
# Run by "26 - Hearth - Operations" (.github/workflows/hearth-operations.yml)
# through scripts/run-remote.sh.
# =============================================================================
set -euo pipefail

postgres_reindex authentik authentik docker exec "$AUTHENTIK_DB_CONTAINER" ||
  die "authentik: the reindex failed or left an invalid index; run postgres-reindex again"
