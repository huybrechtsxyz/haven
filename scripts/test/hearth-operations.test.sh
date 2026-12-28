# shellcheck shell=bash
# Tests for scripts/hearth/operations/*. Run by scripts/test/run.sh.

ops_run() { remote hearth "$SCRIPTS/hearth/operations/$1.sh"; }

test_hearth_postgres_reindex() {
  ops_run postgres-reindex > "$T/out1" 2>&1
  assert_contains "$T/calls" "docker exec haven-authentik-db-1 reindexdb -U authentik --all --concurrently"
  assert_contains "$T/calls" "docker exec haven-authentik-db-1 psql -U authentik -d authentik -Atc SELECT indexrelid::regclass FROM pg_index WHERE NOT indisvalid"
  assert_contains "$T/calls" "docker exec haven-authentik-db-1 psql -U authentik -d postgres -Atc SELECT indexrelid::regclass FROM pg_index WHERE NOT indisvalid"
  assert_contains "$T/out1" "[summary] authentik: PostgreSQL 17.6, 2 databases reindexed, no invalid indexes"
}

test_hearth_postgres_reindex_invalid_index() {
  export FAKE_PSQL_INVALID_DB=authentik FAKE_PSQL_INVALID="authentik_core_user_ccnew"
  assert_fails ops_run postgres-reindex
  assert_contains "$T/failed" "[summary] authentik: database authentik has invalid indexes: authentik_core_user_ccnew"
  assert_contains "$T/failed" "run postgres-reindex again"
  assert_not_contains "$T/failed" "no invalid indexes"
}

test_hearth_postgres_reindex_failure() {
  export FAKE_REINDEX_FAIL=1
  assert_fails ops_run postgres-reindex
  assert_contains "$T/failed" "[summary] authentik: reindexdb failed"
  assert_not_contains "$T/failed" "no invalid indexes"
}

test_hearth_authentik_version_history() {
  export FAKE_PSQL_OUT="2026.5.2 at 2026-12-25 10:00:00+00"
  ops_run authentik-version-history > "$T/out1" 2>&1
  assert_contains "$T/out1" "[summary] authentik-server runs ghcr.io/goauthentik/server:2026.5.2"
  assert_contains "$T/out1" "[summary] newest version history row: 2026.5.2 at 2026-12-25 10:00:00+00"
  assert_contains "$T/out1" "[summary] last migration: "
  assert_contains "$T/calls" "FROM authentik_version_history ORDER BY id DESC LIMIT 15"
  # Read only: no write, no restart.
  assert_not_contains "$T/calls" "INSERT"
  assert_not_contains "$T/calls" "restart"
}
