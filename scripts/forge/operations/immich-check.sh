#!/usr/bin/env bash
# =============================================================================
# Forge: Immich's health, after an upgrade.
#
#   immich-check.sh   (no arguments)
#
# The immich pods and recent events; Postgres's version, data folder and
# extensions; invalid indexes and the vector indexes with their tables' row
# counts; the folders on the immich-postgres volume (the Postgres 19 upgrade
# leaves the old cluster as data/14.bak until it is deleted); the lines of
# the Postgres and Immich server logs about the upgrade, the reindex and the
# schema check. Fails when a deployment is not ready, Postgres is not 19,
# vchord or clip_index / face_index is missing, or an index is invalid.
# Added for the 2026-12-26 Postgres 14 -> 19 upgrade.
#
# Stops nothing, changes nothing. Run by "36 - Forge - Operations"
# (.github/workflows/forge-operations.yml) through scripts/run-remote.sh.
# =============================================================================
set -euo pipefail

immich_check || die "immich: see the errors above"
