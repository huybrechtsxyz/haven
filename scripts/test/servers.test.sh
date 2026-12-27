# shellcheck shell=bash disable=SC2034 # read by the lib functions under test
# Tests for scripts/lib/hearth.sh and scripts/lib/forge.sh. Run by
# scripts/test/run.sh.

test_hearth_targets() {
  load hearth
  local t
  for t in "${HEARTH_DATABASES[@]}"; do assert_eq "$(hearth_target_kind "$t")" database "$t"; done
  for t in "${HEARTH_VOLUMES[@]}"; do assert_eq "$(hearth_target_kind "$t")" volume "$t"; done
  assert_eq "$(hearth_target_path authentik)" "$HAVEN_ROOT/var/data/authentik/postgresql"
  assert_eq "$(hearth_target_path vaultwarden-data)" "$HAVEN_ROOT/var/data/vaultwarden"
  assert_eq "$(hearth_target_dump vaultwarden)" var/backup/hearth/vaultwarden-db.sqlite3
  assert_eq "$(hearth_target_services authentik)" "authentik-server authentik-worker authentik-db"
  assert_eq "$(hearth_target_services ksuite)" ""
  assert_fails hearth_target_kind portainer
  assert_contains "$T/failed" "unknown Hearth target 'portainer'"
  assert_fails hearth_target_dump etc
}

test_hearth_etc_stops_every_service() {
  load hearth
  export FAKE_COMPOSE_SERVICES="caddy vaultwarden"
  assert_eq "$(hearth_target_services etc)" "caddy vaultwarden "
  assert_contains "$TEST_LOG" "docker compose --project-name haven -f $HAVEN_ROOT/etc/docker-compose.yml --env-file $HAVEN_ROOT/etc/.env config --services"
}

test_hearth_authentik_db_wait() {
  load hearth
  authentik_db_wait --fresh 2026-12-27T20:00:00Z
  assert_contains "$TEST_LOG" "docker exec haven-authentik-db-1 pg_isready -U authentik -d authentik"
  assert_contains "$TEST_LOG" "docker logs --since 2026-12-27T20:00:00Z haven-authentik-db-1"
}

test_forge_databases() {
  load forge
  forge_database nextcloud
  assert_eq "$PG_NS/$PG_DEPLOY/$PG_USER" documents/nextcloud-postgres/nextcloud
  forge_database firefly
  assert_eq "$PG_NS/$PG_DEPLOY/$PG_USER" finance/firefly-postgres/firefly
  assert_eq "$(forge_database_dump immich)" var/backup/forge/postgres/immich-postgres.sql
  assert_eq "$(forge_target_kind firefly)" database
  assert_eq "$(forge_target_kind system/gatus)" volume
  assert_fails forge_target_kind gatus
  assert_contains "$T/failed" "unknown Forge target 'gatus'"
}

test_forge_pvc_lookup_and_scaling() {
  need jq
  load forge
  cat > "$T/pv.json" <<'JSON'
{"items":[
 {"spec":{"claimRef":{"namespace":"system","name":"gatus"},"hostPath":{"path":"/var/lib/rancher/k3s/storage/pvc-1_system_gatus"}}},
 {"spec":{"claimRef":{"namespace":"media","name":"jellyfin-config"},"local":{"path":"/var/lib/rancher/k3s/storage/pvc-2"}}}
]}
JSON
  cat > "$T/workloads.json" <<'JSON'
{"items":[
 {"kind":"Deployment","metadata":{"name":"gatus"},"spec":{"template":{"spec":{"volumes":[{"name":"d","persistentVolumeClaim":{"claimName":"gatus"}}]}}}},
 {"kind":"Deployment","metadata":{"name":"other"},"spec":{"template":{"spec":{"volumes":[{"name":"c","configMap":{"name":"x"}}]}}}}
]}
JSON
  export FAKE_KUBE_PV="$T/pv.json" FAKE_KUBE_WORKLOADS="$T/workloads.json"
  assert_eq "$(pvc_host_path system gatus)" /var/lib/rancher/k3s/storage/pvc-1_system_gatus
  assert_eq "$(pvc_host_path media jellyfin-config)" /var/lib/rancher/k3s/storage/pvc-2
  assert_fails pvc_host_path system nothing
  assert_contains "$T/failed" "no local-path volume for PVC system/nothing"
  assert_eq "$(pvc_workloads system gatus)" deployment/gatus

  restore_dir
  scale_down system deployment/gatus
  assert_content "$WORK/replicas" "system deployment/gatus 2"
  assert_contains "$TEST_LOG" "kubectl scale deployment/gatus -n system --replicas=0"
  assert_contains "$TEST_LOG" "kubectl get pods -n system -l app=gatus -o name"
  scale_up
  assert_contains "$TEST_LOG" "kubectl scale deployment/gatus -n system --replicas=2"
}

# The libs must not put a real borg, docker or kubectl in front of the
# stand-ins (the GitHub runner has kubectl and docker in /usr/local/bin and
# /usr/bin).
test_libs_keep_the_stand_ins_first() {
  local server tool
  for server in hearth forge; do
    (
      load "$server"
      for tool in borg docker kubectl; do
        case "$(command -v "$tool")" in
          */scripts/test/fakes/"$tool") ;;
          *) fail "$server lib: $tool is $(command -v "$tool"), not the stand-in" ;;
        esac
      done
    )
  done
}
