# shellcheck shell=bash
# Tests for scripts/forge/restore/*. Run by scripts/test/run.sh.

# A live Forge (PVC folders under $T/storage, the workloads in kubectl's
# stand-in) and one archive, forge-2026-12-28T01:00 (the latest).
_forge() {
  need jq
  local s="$T/storage" a="${HAVEN_ROOT#/}" d=forge-2026-12-28T01:00
  live "$s/firefly-postgres/PG_VERSION" "live pg"
  live "$s/immich-postgres/19/PG_VERSION" "live immich pg"
  live "$s/gatus/data.db" "live gatus"
  live "$s/jellyfin-config/system.xml" "live jellyfin"
  live "$s/kavita-config/kavita.db" "live kavita"

  cat > "$T/pv.json" <<JSON
{"items":[
 {"spec":{"claimRef":{"namespace":"finance","name":"firefly-postgres"},"hostPath":{"path":"$s/firefly-postgres"}}},
 {"spec":{"claimRef":{"namespace":"immich","name":"immich-postgres"},"hostPath":{"path":"$s/immich-postgres"}}},
 {"spec":{"claimRef":{"namespace":"system","name":"gatus"},"hostPath":{"path":"$s/gatus"}}},
 {"spec":{"claimRef":{"namespace":"media","name":"jellyfin-config"},"local":{"path":"$s/jellyfin-config"}}},
 {"spec":{"claimRef":{"namespace":"documents","name":"kavita-config"},"hostPath":{"path":"$s/kavita-config"}}}
]}
JSON
  cat > "$T/workloads.json" <<'JSON'
{"items":[
 {"kind":"Deployment","metadata":{"namespace":"finance","name":"firefly-postgres"},"spec":{"template":{"spec":{"volumes":[{"name":"data","persistentVolumeClaim":{"claimName":"firefly-postgres"}}]}}}},
 {"kind":"Deployment","metadata":{"namespace":"finance","name":"firefly"},"spec":{"template":{"spec":{"containers":[{"name":"app","env":[{"name":"DB_HOST","value":"firefly-postgres"}]}]}}}},
 {"kind":"Deployment","metadata":{"namespace":"finance","name":"firefly-importer"},"spec":{"template":{"spec":{"containers":[{"name":"app","env":[{"name":"FIREFLY_III_URL","value":"http://firefly"}]}]}}}},
 {"kind":"Deployment","metadata":{"namespace":"immich","name":"immich-postgres"},"spec":{"template":{"spec":{"volumes":[{"name":"data","persistentVolumeClaim":{"claimName":"immich-postgres"}}]}}}},
 {"kind":"Deployment","metadata":{"namespace":"immich","name":"immich-server"},"spec":{"template":{"spec":{"containers":[{"name":"app","env":[{"name":"DB_HOSTNAME","value":"immich-postgres"}]}]}}}},
 {"kind":"Deployment","metadata":{"namespace":"system","name":"gatus"},"spec":{"template":{"spec":{"volumes":[{"name":"d","persistentVolumeClaim":{"claimName":"gatus"}}]}}}},
 {"kind":"StatefulSet","metadata":{"namespace":"media","name":"jellyfin"},"spec":{"template":{"spec":{"volumes":[{"name":"c","persistentVolumeClaim":{"claimName":"jellyfin-config"}}]}}}}
]}
JSON

  archive "$d" "$a/var/backup/forge/postgres/firefly-postgres.sql" "firefly dump"
  archive "$d" "$a/var/backup/forge/postgres/immich-postgres.sql" "immich dump"
  mkdir -p "$T/src/gatus" "$T/src/jellyfin" "$FAKE_BORG_ARCHIVES/$d/$a/var/backup/forge/pvc"
  printf 'old gatus' > "$T/src/gatus/data.db"
  printf 'old jellyfin' > "$T/src/jellyfin/system.xml"
  tar cf "$FAKE_BORG_ARCHIVES/$d/$a/var/backup/forge/pvc/system_gatus.tar" -C "$T/src/gatus" .
  tar czf "$FAKE_BORG_ARCHIVES/$d/$a/var/backup/forge/pvc/media_jellyfin-config.tar.gz" -C "$T/src/jellyfin" .
  # A volume whose PVC is gone from the cluster.
  tar cf "$FAKE_BORG_ARCHIVES/$d/$a/var/backup/forge/pvc/gaming_foundry.tar" -C "$T/src/gatus" .

  export FAKE_BORG_LATEST="$d" FAKE_BORG_PASSPHRASE='pass phrase' \
    FAKE_KUBE_PV="$T/pv.json" FAKE_KUBE_WORKLOADS="$T/workloads.json" \
    FAKE_PSQL_IN="$T/psql-in" \
    FAKE_PSQL_OUT=$'ERROR:  role "firefly" already exists\nERROR:  database "firefly" already exists'
}

# forge_run ACTION [TARGET] [ARCHIVE]: runs the script as the workflow does.
forge_run() {
  BORG_PASSPHRASE='pass phrase' BORG_REPO=u2@box:./forge \
    REMOTE_EXPORT="BORG_PASSPHRASE BORG_REPO" \
    remote forge "$SCRIPTS/forge/restore/$1.sh" "${2:--}" "${3:-latest}"
}

_work() { find "$HAVEN_ROOT/var/restore" -mindepth 1 -maxdepth 1 -type d | sort | tail -n 1; }

# _order FIRST SECOND: FIRST appears in the call log before SECOND.
_order() {
  local a b
  a="$(grep -nF -- "$1" "$TEST_LOG" | head -n 1 | cut -d: -f1)"
  b="$(grep -nF -- "$2" "$TEST_LOG" | tail -n 1 | cut -d: -f1)"
  [[ -n "$a" && -n "$b" && "$a" -lt "$b" ]] || fail "[$1] should come before [$2]"
}

test_forge_list_archives() {
  _forge
  forge_run list-archives > "$T/out1"
  assert_contains "$T/out1" "[summary] 1 archives, the latest forge-2026-12-28T01:00"
  assert_contains "$T/out1" "[summary] databases in forge-2026-12-28T01:00: immich firefly"
  assert_contains "$T/out1" "[summary] volumes in forge-2026-12-28T01:00: gaming/foundry media/jellyfin-config system/gatus"
  assert_contains "$T/out1" "[summary] no restore folders on Forge"
  assert_not_contains "$T/out1" "pass phrase"
  assert_missing "$HAVEN_ROOT/var/restore"
}

test_forge_restore_database_firefly() {
  _forge
  forge_run restore-database firefly > "$T/out1"
  local s="$T/storage" w
  w="$(_work)"
  assert_dir "$s/firefly-postgres"
  assert_missing "$s/firefly-postgres/PG_VERSION"
  assert_content "$w/before$s/firefly-postgres/PG_VERSION" "live pg"
  assert_content "$T/psql-in" "firefly dump"
  assert_missing "$w/archive"
  assert_contains "$TEST_LOG" "kubectl scale deployment/firefly -n finance --replicas=0"
  assert_not_contains "$TEST_LOG" "deployment/firefly-importer"
  assert_contains "$TEST_LOG" "borg extract --stdout u2@box:./forge::forge-2026-12-28T01:00 ${HAVEN_ROOT#/}/var/backup/forge/postgres/firefly-postgres.sql"
  assert_contains "$TEST_LOG" "kubectl exec -i -n finance deploy/firefly-postgres -- psql -U firefly -d postgres -q"
  # The Postgres stops before its folder moves, starts on the empty one,
  # then loads; the app starts after the database.
  _order "scale deployment/firefly-postgres -n finance --replicas=0" "scale deployment/firefly-postgres -n finance --replicas=1"
  _order "kubectl logs -n finance deploy/firefly-postgres" "psql -U firefly -d postgres -q"
  _order "scale deployment/firefly-postgres -n finance --replicas=2" "scale deployment/firefly -n finance --replicas=2"
  assert_content "$w/replicas" $'finance deployment/firefly 2\nfinance deployment/firefly-postgres 2'
  assert_contains "$T/out1" "[summary] archive forge-2026-12-28T01:00: database firefly, apps stopped: deployment/firefly"
  assert_contains "$T/out1" "[summary] firefly: dump loaded into an empty database, 2 ERROR lines (2 expected), 5 tables, 5 transactions"
  assert_not_contains "$T/out1" "::warning::"
}

test_forge_restore_database_refuses() {
  _forge
  assert_fails forge_run restore-database system/gatus
  assert_contains "$T/failed" "system/gatus is a volume: use restore-volume"
  assert_fails forge_run restore-database
  assert_contains "$T/failed" "target is required"
  assert_fails forge_run restore-database firefly hearth-2026-12-28T01:00
  assert_contains "$T/failed" "does not start with forge-"
  assert_fails forge_run restore-database nextcloud
  assert_contains "$T/failed" "holds no nextcloud dump"
  # No app found: refuses before it stops anything.
  jq '{items: [.items[] | select(.metadata.name != "firefly")]}' "$T/workloads.json" > "$T/w2.json"
  FAKE_KUBE_WORKLOADS="$T/w2.json" assert_fails forge_run restore-database firefly
  assert_contains "$T/failed" "no workload in finance uses firefly-postgres"
  assert_not_contains "$TEST_LOG" "kubectl scale"
  assert_content "$T/storage/firefly-postgres/PG_VERSION" "live pg"
  assert_eq "$(ls "$HAVEN_ROOT/var/restore")" "" "no restore folder left"
}

test_forge_restore_volume_gatus_then_rollback() {
  _forge
  local s="$T/storage" w
  forge_run restore-volume system/gatus > "$T/out1"
  w="$(_work)"
  assert_content "$s/gatus/data.db" "old gatus"
  assert_content "$w/before$s/gatus/data.db" "live gatus"
  assert_missing "$w/archive"
  assert_content "$w/replicas" "system deployment/gatus 2"
  _order "scale deployment/gatus -n system --replicas=0" "scale deployment/gatus -n system --replicas=2"
  assert_contains "$T/out1" "[summary] system/gatus: folder restored ($s/gatus)"

  : > "$TEST_LOG"
  forge_run restore-rollback > "$T/out2"
  assert_content "$s/gatus/data.db" "live gatus"
  assert_content "$w/after$s/gatus/data.db" "old gatus"
  _order "scale deployment/gatus -n system --replicas=0" "scale deployment/gatus -n system --replicas=2"
  assert_not_contains "$TEST_LOG" "firefly"
  assert_contains "$T/out2" "[summary] put back $s/gatus"
}

test_forge_restore_volume_old_tar_gz_and_refusals() {
  _forge
  forge_run restore-volume media/jellyfin-config > "$T/out1"
  assert_content "$T/storage/jellyfin-config/system.xml" "old jellyfin"
  assert_contains "$TEST_LOG" "kubectl scale statefulset/jellyfin -n media --replicas=0"
  assert_fails forge_run restore-volume finance/firefly-postgres
  assert_contains "$T/failed" "is a database volume: use restore-database"
  assert_fails forge_run restore-volume firefly
  assert_contains "$T/failed" "firefly is a database: use restore-database"
  assert_fails forge_run restore-volume documents/kavita-config
  assert_contains "$T/failed" "does not hold documents/kavita-config"
  assert_content "$T/storage/kavita-config/kavita.db" "live kavita"
}

test_forge_restore_all_then_rollback_then_cleanup() {
  _forge
  local s="$T/storage" w
  forge_run restore-all > "$T/out1"
  w="$(_work)"
  assert_content "$s/gatus/data.db" "old gatus"
  assert_content "$s/jellyfin-config/system.xml" "old jellyfin"
  assert_missing "$s/firefly-postgres/PG_VERSION"
  assert_missing "$s/immich-postgres/19"
  assert_content "$T/psql-in" "immich dumpfirefly dump"
  assert_content "$s/kavita-config/kavita.db" "live kavita"
  assert_contains "$T/out1" "gaming/foundry: no such PVC on Forge, left out"
  # Every app stops before the first folder changes.
  _order "scale deployment/immich-server -n immich --replicas=0" "kubectl logs"
  _order "scale deployment/firefly -n finance --replicas=0" "kubectl logs"

  forge_run restore-rollback > "$T/out2"
  assert_content "$s/gatus/data.db" "live gatus"
  assert_content "$s/jellyfin-config/system.xml" "live jellyfin"
  assert_content "$s/firefly-postgres/PG_VERSION" "live pg"
  assert_content "$s/immich-postgres/19/PG_VERSION" "live immich pg"
  assert_fails forge_run restore-rollback
  assert_contains "$T/failed" "no restore to roll back"

  forge_run list-archives > "$T/out3"
  assert_contains "$T/out3" "rolled back"
  forge_run restore-cleanup > "$T/out4"
  assert_contains "$T/out4" "[summary] removed $(basename "$w")"
  assert_eq "$(ls "$HAVEN_ROOT/var/restore")" "" "restore folders removed"
}

# A restore that fails before it moved anything starts what it stopped.
test_forge_restore_failure_before_a_change_scales_up() {
  _forge
  printf 'not a tar' > "$FAKE_BORG_ARCHIVES/forge-2026-12-28T01:00/${HAVEN_ROOT#/}/var/backup/forge/pvc/system_gatus.tar"
  assert_fails forge_run restore-volume system/gatus
  assert_contains "$T/failed" "tar could not unpack"
  assert_contains "$T/failed" "stopped before it changed anything"
  assert_contains "$TEST_LOG" "kubectl scale deployment/gatus -n system --replicas=2"
  assert_content "$T/storage/gatus/data.db" "live gatus"
}

# restore-test (Plan B step 33): the latest archive into throwaway pods.
_forge_rt() {
  _forge
  local a="${HAVEN_ROOT#/}" d=forge-2026-12-28T01:00
  archive "$d" "$a/var/backup/forge/postgres/nextcloud-postgres.sql" "nextcloud dump"
  archive "$d" "$a/var/backup/forge/datastore/state.db" "datastore"
  cat > "$T/answers" <<'ANSWERS'
* get deployment/immich-postgres -n immich -o json *	{"spec":{"template":{"spec":{"containers":[{"name":"postgres","image":"vectorchord:pg19","args":["-c","shared_preload_libraries=vchord.so"]}],"volumes":[{"name":"data","persistentVolumeClaim":{"claimName":"immich-postgres"}},{"name":"shm","emptyDir":{"medium":"Memory"}}]}}}}
ANSWERS
  export FAKE_KUBE_ANSWERS="$T/answers" \
    FAKE_PSQL_OUT=$'ERROR:  role "x" already exists\nERROR:  database "x" already exists'
  : > "$T/psql-in"
}

_forge_nothing_live_changed() {
  assert_not_contains "$TEST_LOG" "kubectl scale"
  assert_content "$T/storage/firefly-postgres/PG_VERSION" "live pg"
  assert_content "$T/storage/gatus/data.db" "live gatus"
  [[ -z "$(find "$HAVEN_ROOT/var/restore" -mindepth 1 2>/dev/null)" ]] || fail "restore folder left behind"
}

test_forge_restore_test_passes() {
  _forge_rt
  forge_run restore-test > "$T/out1"
  assert_contains "$T/out1" "[summary] ok: immich: dump loaded, 2 ERROR lines (expected), 5 tables, 5 assets (live 5)"
  assert_contains "$T/out1" "[summary] ok: nextcloud: dump loaded, 2 ERROR lines (expected), 5 tables, 5 file-cache rows (live 5)"
  assert_contains "$T/out1" "[summary] ok: firefly: dump loaded, 2 ERROR lines (expected), 5 tables, 5 transactions (live 5)"
  assert_contains "$T/out1" "[summary] ok: k3s datastore: integrity ok, 3 rows"
  assert_contains "$T/out1" "[summary] ok: system_gatus.tar: "
  assert_contains "$T/out1" "[summary] ok: media_jellyfin-config.tar.gz: "
  assert_contains "$T/out1" "[summary] restore test of forge-2026-12-28T01:00 passed; nothing live was changed"
  # Each dump streamed into its throwaway pod, one after the other.
  assert_content "$T/psql-in" "immich dumpnextcloud dumpfirefly dump"
  assert_contains "$TEST_LOG" "kubectl exec -i -n immich restore-test-immich -- psql -U immich -d postgres -q"
  assert_contains "$TEST_LOG" "kubectl delete pod restore-test-firefly -n finance --ignore-not-found --wait=true"
  _order "kubectl delete pod restore-test-immich -n immich --ignore-not-found --wait=true" "kubectl apply"
  _forge_nothing_live_changed
  assert_not_contains "$T/out1" "pass phrase"
}

test_forge_restore_test_pod_is_a_copy_without_the_live_volume() {
  _forge_rt
  need jq
  # forge_rt_pod_spec, as the script builds it (kept in the restore folder
  # only while the script runs): rebuild it here from the same stand-in.
  load forge
  PG_NS=immich PG_DEPLOY=immich-postgres
  forge_rt_pod_spec restore-test-immich > "$T/pod.json"
  assert_eq "$(jq -r '.metadata.labels["haven.restore-test"]' "$T/pod.json")" "restore-test-immich"
  assert_eq "$(jq -r '.metadata.namespace' "$T/pod.json")" "immich"
  assert_eq "$(jq -r '.spec.restartPolicy' "$T/pod.json")" "Never"
  assert_eq "$(jq -r '.spec.containers[0].image' "$T/pod.json")" "vectorchord:pg19"
  assert_eq "$(jq -c '.spec.containers[0].args' "$T/pod.json")" '["-c","shared_preload_libraries=vchord.so"]'
  assert_eq "$(jq -c '.spec.volumes' "$T/pod.json")" '[{"name":"data","emptyDir":{}},{"name":"shm","emptyDir":{"medium":"Memory"}}]'
  assert_eq "$(jq -r '[.. | .persistentVolumeClaim? // empty] | length' "$T/pod.json")" "0"
}

test_forge_restore_test_fails_and_still_cleans_up() {
  _forge_rt
  rm "$FAKE_BORG_ARCHIVES/forge-2026-12-28T01:00/${HAVEN_ROOT#/}/var/backup/forge/postgres/nextcloud-postgres.sql"
  export FAKE_SQLITE_INTEGRITY="wrong # of entries in index"
  printf 'not a tar' > "$FAKE_BORG_ARCHIVES/forge-2026-12-28T01:00/${HAVEN_ROOT#/}/var/backup/forge/pvc/system_gatus.tar"
  assert_fails forge_run restore-test
  assert_contains "$T/failed" "[summary] FAILED: nextcloud: no dump in forge-2026-12-28T01:00"
  assert_contains "$T/failed" "[summary] FAILED: k3s datastore: integrity_check says: wrong # of entries in index"
  assert_contains "$T/failed" "[summary] FAILED: system_gatus.tar: the tar does not read"
  assert_contains "$T/failed" "3 restore test check(s) failed"
  # The pods it made are deleted on exit too.
  assert_contains "$TEST_LOG" "kubectl delete pod restore-test-immich -n immich --ignore-not-found --wait=false"
  assert_contains "$TEST_LOG" "kubectl delete pod restore-test-firefly -n finance --ignore-not-found --wait=false"
  _forge_nothing_live_changed
}

# An empty database (Firefly before its first import) restores empty: ok
# when live is empty too, FAILED when live has rows.
test_forge_restore_test_empty_database_as_live() {
  _forge_rt
  cat >> "$T/answers" <<'ANSWERS'
* exec -n finance restore-test-firefly -- psql -U firefly -d firefly -tAc select count(*) from transaction_journals *	0
* exec -n finance deploy/firefly-postgres -- psql -U firefly -d firefly -tAc select count(*) from transaction_journals *	0
ANSWERS
  forge_run restore-test > "$T/out1"
  assert_contains "$T/out1" "[summary] ok: firefly: dump loaded, 2 ERROR lines (expected), 5 tables, 0 transactions (live 0: empty, as live)"
  assert_contains "$T/out1" "passed; nothing live was changed"
}

test_forge_restore_test_empty_copy_of_a_full_database_fails() {
  _forge_rt
  cat >> "$T/answers" <<'ANSWERS'
* exec -n finance restore-test-firefly -- psql -U firefly -d firefly -tAc select count(*) from transaction_journals *	0
ANSWERS
  assert_fails forge_run restore-test
  assert_contains "$T/failed" "[summary] FAILED: firefly: 5 tables, 0 transactions in the restored database (live 5)"
}
