# shellcheck shell=bash
# Tests for scripts/forge/operations/*. Run by scripts/test/run.sh.

# Jellyfin's and Immich's volumes under $T/storage, and an empty answer file
# for kubectl's stand-in (answer adds to it).
_ops() {
  need jq
  local s="$T/storage"
  export FAKE_KUBE_ANSWERS="$T/answers" FAKE_KUBE_PV="$T/pv.json"
  : > "$FAKE_KUBE_ANSWERS"
  live "$s/jellyfin-config/data/jellyfin.db" "live db"
  live "$s/jellyfin-config/data/jellyfin.db-wal" "live wal"
  printf '<S>\n  <IsStartupWizardCompleted>true</IsStartupWizardCompleted>\n</S>\n' \
    > "$s/jellyfin-config/config.xml.tmp"
  mkdir -p "$s/jellyfin-config/config" "$s/immich-postgres/19"
  mv "$s/jellyfin-config/config.xml.tmp" "$s/jellyfin-config/config/system.xml"
  cat > "$FAKE_KUBE_PV" <<JSON
{"items":[
 {"spec":{"claimRef":{"namespace":"media","name":"jellyfin-config"},"hostPath":{"path":"$s/jellyfin-config"}}},
 {"spec":{"claimRef":{"namespace":"immich","name":"immich-postgres"},"hostPath":{"path":"$s/immich-postgres"}}}
]}
JSON
}

# answer PATTERN [OUTPUT] [EXIT CODE]: how kubectl's stand-in answers a call
# matching PATTERN (a glob on " ARGS "); earlier answers win.
answer() { printf '%s\t%s\t%s\n' "$1" "${2:--}" "${3:-0}" >> "$FAKE_KUBE_ANSWERS"; }

fops() { remote forge "$SCRIPTS/forge/operations/$1.sh"; }

_called_before() {
  local a b
  a="$(grep -nF -- "$1" "$T/calls" | head -n 1 | cut -d: -f1)"
  b="$(grep -nF -- "$2" "$T/calls" | tail -n 1 | cut -d: -f1)"
  [[ -n "$a" && -n "$b" && "$a" -lt "$b" ]] || fail "[$1] should come before [$2]"
}

# --- postgres-reindex -------------------------------------------------------

_reindex_answers() {
  answer "*SHOW server_version*" "16.16"
  answer "*SELECT datname FROM pg_database*" 'postgres\nappdb'
  answer "*NOT indisvalid*"
  answer "* reindexdb *"
}

test_forge_postgres_reindex() {
  _ops
  _reindex_answers
  fops postgres-reindex > "$T/out1" 2>&1
  assert_contains "$T/calls" "kubectl exec -n documents deploy/nextcloud-postgres -- reindexdb -U nextcloud --all --concurrently"
  assert_contains "$T/calls" "kubectl exec -n finance deploy/firefly-postgres -- reindexdb -U firefly --all --concurrently"
  assert_contains "$T/out1" "[summary] nextcloud: PostgreSQL 16.16, 2 databases reindexed, no invalid indexes"
  assert_contains "$T/out1" "[summary] firefly: PostgreSQL 16.16, 2 databases reindexed, no invalid indexes"
}

test_forge_postgres_reindex_invalid_index() {
  _ops
  answer "*nextcloud-postgres*-d appdb*NOT indisvalid*" "oc_filecache_ccnew"
  _reindex_answers
  assert_fails fops postgres-reindex
  assert_contains "$T/failed" "[summary] nextcloud: database appdb has invalid indexes: oc_filecache_ccnew"
  # Firefly is still reindexed.
  assert_contains "$T/failed" "[summary] firefly: PostgreSQL 16.16, 2 databases reindexed, no invalid indexes"
  assert_contains "$T/failed" "run postgres-reindex again"
}

# --- certificates -----------------------------------------------------------

_cert_answers() {
  answer "* get clusterissuers -o jsonpath=*" "letsencrypt"
  answer "* get clusterissuer letsencrypt *" "True"
  answer "*custom-columns=NS:.metadata.namespace,NAME:.metadata.name,NOT_AFTER:.status.notAfter *" \
    'media jellyfin-tls 2027-02-01T00:00:00Z\nimmich immich-tls 2027-01-15T00:00:00Z'
  answer "*custom-columns=NS:.metadata.namespace,NAME:.metadata.name *" 'media jellyfin-tls\nimmich immich-tls'
  answer "* get certificate -n media jellyfin-tls *" "True"
}

test_forge_certificates() {
  _ops
  answer "* get certificate -n immich immich-tls *" "True"
  _cert_answers
  fops certificates > "$T/out1" 2>&1
  assert_contains "$T/out1" "[summary] 1 ClusterIssuers and 2 Certificates, all Ready"
  assert_contains "$T/out1" "[summary] first to expire: immich/immich-tls on 2027-01-15T00:00:00Z"
}

test_forge_certificates_not_ready() {
  _ops
  answer "* get certificate -n immich immich-tls *" "False"
  _cert_answers
  assert_fails fops certificates
  assert_contains "$T/failed" "[summary] Certificate immich/immich-tls is not Ready"
  assert_contains "$T/failed" "1 of 1 ClusterIssuers and 2 Certificates are not Ready"
}

# --- nextcloud --------------------------------------------------------------

test_forge_nextcloud_files_scan_and_cleanup() {
  _ops
  answer "* php occ files:scan --all *" \
    'Starting scan for user 1 out of 1 (admin)\n+---------+-------+--------+\n| Folders | Files | Errors |\n+---------+-------+--------+\n| 12      | 345   | 0      |\n+---------+-------+--------+'
  answer "* php occ files:cleanup *" '0 orphaned file cache entries deleted\n2 orphaned mount entries deleted'
  fops nextcloud-files-scan > "$T/out1" 2>&1
  assert_contains "$T/calls" "kubectl exec -n documents deploy/nextcloud -c nextcloud -- php occ files:scan --all"
  assert_contains "$T/out1" "[summary] nextcloud files:scan: Folders 12, Files 345, Errors 0"
  fops nextcloud-files-cleanup > "$T/out2" 2>&1
  assert_contains "$T/out2" "[summary] nextcloud files:cleanup: 0 orphaned file cache entries deleted"
  assert_contains "$T/out2" "[summary] nextcloud files:cleanup: 2 orphaned mount entries deleted"
}

test_forge_nextcloud_occ_failure() {
  _ops
  answer "* php occ files:scan --all *" "Nextcloud is in maintenance mode" 1
  assert_fails fops nextcloud-files-scan
  assert_contains "$T/failed" "occ files:scan --all failed (exit 1)"
}

# --- jellyfin ---------------------------------------------------------------

test_forge_jellyfin_db_check() {
  _ops
  live "$T/storage/jellyfin-config/data/db-replaced-20261226T120000Z/jellyfin.db" "old"
  fops jellyfin-db-check > "$T/out1" 2>&1
  assert_contains "$T/out1" "[summary] jellyfin: quick_check ok (jellyfin.db"
  assert_contains "$T/out1" "[summary] jellyfin: 1 db-replaced-* folders kept"
  # A copy was checked; the live files are untouched.
  assert_content "$T/storage/jellyfin-config/data/jellyfin.db" "live db"

  export FAKE_QUICK_CHECK="*** in database main *** Page 12: btreeInitPage() returns error code 11"
  assert_fails fops jellyfin-db-check
  assert_contains "$T/failed" "[summary] jellyfin: quick_check did not report ok"
}

test_forge_jellyfin_db_recreate() {
  _ops
  local d="$T/storage/jellyfin-config/data" aside
  fops jellyfin-db-recreate > "$T/out1" 2>&1
  aside="$(find "$d" -mindepth 1 -maxdepth 1 -type d -name 'db-replaced-*')"
  assert_dir "$aside"
  assert_content "$aside/jellyfin.db" "live db"
  assert_content "$aside/jellyfin.db-wal" "live wal"
  assert_missing "$d/jellyfin.db"
  assert_contains "$T/storage/jellyfin-config/config/system.xml" "<IsStartupWizardCompleted>false</IsStartupWizardCompleted>"
  _called_before "kubectl scale deployment/jellyfin -n media --replicas=0" "kubectl scale deployment/jellyfin -n media --replicas=1"
  assert_contains "$T/out1" "[summary] jellyfin: new empty database; the old one is in $aside"
}

test_forge_jellyfin_db_recreate_pod_does_not_stop() {
  _ops
  answer "* get pods -n media -l * -o name *" "pod/jellyfin-0"
  local d="$T/storage/jellyfin-config/data"
  assert_fails fops jellyfin-db-recreate
  assert_contains "$T/failed" "database is not touched: starting Jellyfin again"
  assert_content "$d/jellyfin.db" "live db"
  assert_eq "$(find "$d" -name 'db-replaced-*' | wc -l | tr -d ' ')" "0" "db-replaced folders"
  assert_contains "$T/storage/jellyfin-config/config/system.xml" "<IsStartupWizardCompleted>true</IsStartupWizardCompleted>"
  _called_before "kubectl scale deployment/jellyfin -n media --replicas=0" "kubectl scale deployment/jellyfin -n media --replicas=1"
}

test_forge_jellyfin_db_replaced_cleanup() {
  _ops
  local d="$T/storage/jellyfin-config/data"
  fops jellyfin-db-replaced-cleanup > "$T/out0" 2>&1
  assert_contains "$T/out0" "[summary] jellyfin: no db-replaced-* folders, nothing deleted"

  live "$d/db-replaced-20261226T120000Z/jellyfin.db" "old"
  live "$d/db-replaced-note" "a file, not a folder"
  live "$d/keep/x" "other"
  if [[ "$(uname -o)" != "Msys" ]]; then
    live "$T/outside/precious" "outside"
    ln -s "$T/outside" "$d/db-replaced-link"
  fi
  fops jellyfin-db-replaced-cleanup > "$T/out1" 2>&1
  assert_missing "$d/db-replaced-20261226T120000Z"
  assert_file "$d/db-replaced-note"
  assert_file "$d/keep/x"
  assert_file "$d/jellyfin.db"
  if [[ "$(uname -o)" != "Msys" ]]; then
    assert_content "$T/outside/precious" "outside"
    assert_contains "$T/out1" "skipped $d/db-replaced-link"
  fi
  assert_contains "$T/out1" "[summary] jellyfin: deleted db-replaced-20261226T120000Z"
  assert_contains "$T/out1" "[summary] jellyfin: 1 db-replaced-* folders deleted"
}

# --- immich -----------------------------------------------------------------

_immich_answers() {
  answer "* get deployments -n immich --no-headers -o custom-columns=NAME:.metadata.name,READY:.status.readyReplicas,WANT:.spec.replicas *" \
    'immich-server 1 1\nimmich-postgres 1 1'
  answer "*SHOW server_version_num*" "190002"
  answer "*SHOW server_version*" "19.2"
  answer "*SHOW data_directory*" "/var/lib/postgresql/data/19"
  answer "*FROM pg_extension*" 'vchord 0.5.3\nvector 0.8.0'
  answer "*NOT indisvalid*"
  answer "*indexname = 'clip_index'*" "CREATE INDEX clip_index ON smart_search USING vchordrq"
  answer "*indexname = 'face_index'*" "CREATE INDEX face_index ON face_search USING vchordrq"
  answer "*indexname IN*" "2"
  answer "*SELECT count(*) FROM asset*" "1234"
  answer "*SELECT count(*)*" "10"
}

test_forge_immich_check() {
  _ops
  _immich_answers
  fops immich-check > "$T/out1" 2>&1
  assert_contains "$T/out1" "[summary] immich: deployments ready, Postgres 19.2, vchord installed, clip_index and face_index present, no invalid indexes, 1234 assets"
}

test_forge_immich_check_after_a_bad_upgrade() {
  _ops
  answer "*SHOW server_version_num*" "140015"
  answer "*SHOW server_version*" "14.15"
  answer "*indexname = 'face_index'*"
  answer "*FROM pg_extension*" 'vector 0.8.0'
  _immich_answers
  assert_fails fops immich-check
  assert_contains "$T/failed" "[summary] immich: Postgres is 14.15, not 19"
  assert_contains "$T/failed" "[summary] immich: extension vchord is missing (immich-restart)"
  assert_contains "$T/failed" "[summary] immich: index face_index is missing (immich-restart)"
  assert_not_contains "$T/failed" "deployments ready"
}

test_forge_immich_restart() {
  _ops
  _immich_answers
  fops immich-restart > "$T/out1" 2>&1
  _called_before "kubectl rollout restart deployment/immich-server -n immich" "kubectl rollout status deployment/immich-server -n immich"
  assert_contains "$T/out1" "[summary] immich: server restarted; both vector indexes present after about 10 s"
  assert_contains "$T/out1" "[summary] immich: deployments ready, Postgres 19.2"
}

# --- helm-uninstall (on the runner) -----------------------------------------

test_forge_helm_uninstall_check() {
  export HAVEN_MODULES_DIR="$T/modules"
  mkdir -p "$HAVEN_MODULES_DIR"
  printf 'kind: module\nmeta:\n  name: gatus\n' > "$HAVEN_MODULES_DIR/gatus.yaml"
  local h="$SCRIPTS/forge/operations/helm-uninstall.sh"
  bash "$h" --check games/rpgkeeper > "$T/out1" 2>&1
  assert_contains "$T/out1" "OK: will uninstall release 'rpgkeeper' in namespace 'games'."
  assert_fails bash "$h" --check system/gatus
  assert_contains "$T/failed" "'gatus' is still a strata module"
  assert_fails bash "$h" --check kube-system/traefik
  assert_contains "$T/failed" "kube-system holds k3s's own charts"
  assert_fails bash "$h" --check rpgkeeper
  assert_contains "$T/failed" "needs target <namespace>/<release>"
  assert_fails bash "$h" --check games/Bad_Name
  assert_contains "$T/failed" "is not a valid Helm release name"
}

# --- firefly-import ---------------------------------------------------------

# The haven-data import folder under $T/mnt with two statements that have
# their .json, one without, and a lone .json; the job's JSON as kubectl
# create --dry-run prints it (with the ping URL's variable).
_firefly() {
  _ops
  export HAVEN_MNT="$T/mnt" HAVEN_LOG_DIR="$T/log" FAKE_KUBE_APPLIED="$T/applied"
  local d="$HAVEN_MNT/haven-data-docs/import/firefly"
  mkdir -p "$d" "$HAVEN_LOG_DIR"
  live "$d/BE00 0000 0000 0000 2027-01.csv" "a"
  live "$d/BE00 0000 0000 0000 2027-01.json" "{}"
  live "$d/camt.xml" "b"
  live "$d/camt.json" "{}"
  live "$d/other.csv" "c"
  live "$d/config-only.json" "{}"
  answer "* create job firefly-import-* --from=cronjob/firefly-importer-auto-import -n finance --dry-run=client -o json *" \
    '{"spec":{"template":{"spec":{"containers":[{"env":[{"name":"WEB_SERVER","value":"false"},{"name":"HC_PING_URL","valueFrom":{"secretKeyRef":{"name":"x","key":"ping-url"}}}]}]}}}}'
}

# The importer output as kubectl logs shows it: the wrapper's lines and the
# importer's (with an amount, which must stay out of the summary).
_firefly_logs() {
  answer "* logs job/firefly-import-* -n finance *" \
    "haven-firefly-import: 2 statements with a .json\nImported transaction \"Groceries\" EUR 12.34\nhaven-firefly-import: the importer exited $1\nhaven-firefly-import: $2"
}

test_forge_firefly_import() {
  _firefly
  answer "* get job firefly-import-* -n finance *" "SuccessCriteriaMet Complete"
  _firefly_logs 0 "2 statements moved to firefly-done/2027-01-03T040000"
  fops firefly-import > "$T/out1" 2>&1
  assert_contains "$T/out1" "[summary] firefly-import: 2 statements with a .json, 1 without one (the importer skips those)"
  assert_contains "$T/out1" "[summary] firefly-import: the importer exited 0"
  assert_contains "$T/out1" "[summary] firefly-import: 2 statements moved to firefly-done/2027-01-03T040000"
  assert_contains "$T/out1" "[summary] firefly-import: 1 lines of importer output, in $T/log/haven-firefly-import.log on Forge"
  assert_contains "$T/out1" "completed"
  # No file name (account numbers) and no importer line in the output.
  assert_not_contains "$T/out1" "BE00"
  assert_not_contains "$T/out1" "Groceries"
  assert_contains "$T/log/haven-firefly-import.log" "Imported transaction \"Groceries\" EUR 12.34"
  assert_mode "$T/log/haven-firefly-import.log" 600
  # The job runs without the ping, and is deleted again.
  assert_eq "$(jq -c '.spec.template.spec.containers[0].env' "$T/applied")" '[{"name":"WEB_SERVER","value":"false"}]'
  _called_before "kubectl apply -f -" "kubectl delete job -n finance firefly-import-"
}

test_forge_firefly_import_fails_and_still_deletes_the_job() {
  _firefly
  answer "* get job firefly-import-* -n finance *" "FailureTarget Failed"
  _firefly_logs 1 "nothing moved: the importer's output is in firefly-done/failed-2027-01-03T040000/import.log"
  assert_fails fops firefly-import
  assert_contains "$T/failed" "[summary] firefly-import: the importer exited 1"
  assert_contains "$T/failed" "firefly-import: job firefly-import-"
  assert_contains "$T/failed" "failed: see the lines above"
  assert_not_contains "$T/failed" "Groceries"
  assert_contains "$T/calls" "kubectl delete job -n finance firefly-import-"
}

test_forge_firefly_import_never_finishes() {
  _firefly
  answer "* get job firefly-import-* -n finance *"
  _firefly_logs 0 "x"
  assert_fails fops firefly-import
  assert_contains "$T/failed" "did not finish within 15 minutes"
  assert_contains "$T/calls" "kubectl delete job -n finance firefly-import-"
}

test_forge_firefly_import_without_the_folder() {
  _ops
  export HAVEN_MNT="$T/mnt"
  assert_fails fops firefly-import
  assert_contains "$T/failed" "is haven-data mounted? (35 check)"
  assert_not_contains "$T/calls" "create job"
}

# --- the CronJob's wrapper (services/forge/firefly-importer/files) ----------

# Runs auto-import.sh with a php stand-in: the importer prints a line and
# exits $1; php -r (the ping) logs its URL to $T/pings.
_wrapper() {
  local bin="$T/bin"
  mkdir -p "$bin" "$T/in" "$T/done"
  cat > "$bin/php" <<'PHP'
#!/usr/bin/env bash
if [[ "$1" == "-r" ]]; then echo "$3" >> "$T/pings"; exit 0; fi
echo "Imported transaction \"Groceries\" EUR 12.34"
exit "${FAKE_IMPORT_RC:-0}"
PHP
  chmod +x "$bin/php"
  FAKE_IMPORT_RC="$1" PATH="$bin:$PATH" IMPORT_DIR="$T/in" DONE_DIR="$T/done" IMPORT_OUTPUT="$T/import.out" \
    sh "$(dirname "$SCRIPTS")/services/forge/firefly-importer/files/auto-import.sh"
}

test_firefly_wrapper_moves_what_it_imported() {
  live "$T/in/bank 2027-01.csv" "a"
  live "$T/in/bank 2027-01.json" "{}"
  live "$T/in/other.csv" "c"
  live "$T/in/config-only.json" "{}"
  HC_PING_URL="https://hc.example/p" _wrapper 0 > "$T/out1" 2>&1
  assert_contains "$T/out1" "haven-firefly-import: 1 statements with a .json"
  assert_contains "$T/out1" "haven-firefly-import: the importer exited 0"
  assert_contains "$T/out1" "haven-firefly-import: 1 statements moved to firefly-done/"
  local run
  run="$(ls "$T/done")"
  assert_file "$T/done/$run/bank 2027-01.csv"
  assert_file "$T/done/$run/bank 2027-01.json"
  assert_contains "$T/done/$run/import.log" "Groceries"
  # What was not imported stays.
  assert_file "$T/in/other.csv"
  assert_file "$T/in/config-only.json"
  assert_missing "$T/in/bank 2027-01.csv"
  assert_content "$T/pings" "$(printf 'https://hc.example/p/start\nhttps://hc.example/p/0')"
}

test_firefly_wrapper_moves_nothing_when_the_import_fails() {
  live "$T/in/bank.csv" "a"
  live "$T/in/bank.json" "{}"
  HC_PING_URL="https://hc.example/p" assert_fails _wrapper 1
  assert_contains "$T/failed" "haven-firefly-import: nothing moved"
  assert_file "$T/in/bank.csv"
  assert_file "$T/in/bank.json"
  local run
  run="$(ls "$T/done")"
  assert_eq "${run%%-2*}" "failed" "the folder name"
  assert_contains "$T/done/$run/import.log" "Groceries"
  assert_content "$T/pings" "$(printf 'https://hc.example/p/start\nhttps://hc.example/p/1')"
}

test_firefly_wrapper_without_ping_and_nothing_to_import() {
  _wrapper 0 > "$T/out1" 2>&1
  assert_contains "$T/out1" "haven-firefly-import: 0 statements with a .json"
  assert_missing "$T/pings"
  assert_eq "$(ls "$T/done" | wc -l | tr -d ' ')" "0" "folders in done"
}
