# shellcheck shell=bash
# Checks on .github/ that keep private data out of this repository's public
# Actions logs (Plan B step 14). Run by scripts/test/run.sh.

WORKFLOWS="$(dirname "$SCRIPTS")/.github"

# GitHub prints repository variables in the log (in a script and in env:).
# The Storage Box names come from Infisical instead.
test_workflows_read_no_storagebox_variables() {
  if grep -rnE '(vars|secrets)\.STORAGEBOX_' "$WORKFLOWS" > "$T/found"; then
    fail "Storage Box names must come from Infisical (strata values get), not GitHub: $(cat "$T/found")"
  fi
}

# A workflow that fetches a Storage Box host or sub-account must mask it
# (::add-mask::) before anything can print it.
test_workflows_mask_storagebox_names() {
  local file found=0
  while IFS= read -r file; do
    found=1
    # shellcheck disable=SC2016 # the literal text of the workflow line
    grep -qF 'echo "::add-mask::$VALUE"' "$file" ||
      fail "$file reads a Storage Box host or sub-account without masking it"
  done < <(grep -rlE 'STORAGEBOX_[A-Z_]*(HOST|_SUB)\b' "$WORKFLOWS/workflows")
  [[ $found -eq 1 ]] || fail "no workflow reads the Storage Box names: the check looks at the wrong place"
}

# Caddy's and Authentik's logs hold visitors' IPs and user names: a successful
# Hearth deploy must not print them (only the container gate, on failure).
# The k3s server flags live in one place (k3s_exec in vars/main.yml): a flag
# typed into a playbook would differ from what k3s-upgrade compares against,
# and a world-readable kubeconfig (644) is cluster-admin for every local user.
test_k3s_flags_come_from_k3s_exec() {
  local forge
  forge="$(dirname "$SCRIPTS")/deploy/ansible-forge"
  assert_contains "$forge/vars/main.yml" 'k3s_exec: "server --write-kubeconfig-mode=600"'
  assert_not_contains "$forge/forge-init.yml" "--write-kubeconfig-mode"
  assert_not_contains "$forge/forge-maintenance.yml" "--write-kubeconfig-mode"
  assert_not_contains "$forge/tasks/k3s-install.yml" "--write-kubeconfig-mode"
  assert_contains "$forge/tasks/k3s-install.yml" 'INSTALL_K3S_EXEC: "{{ k3s_exec }}"'
  assert_contains "$forge/forge-init.yml" "include_tasks: tasks/k3s-install.yml"
  assert_contains "$forge/forge-maintenance.yml" "include_tasks: tasks/k3s-install.yml"
}

# Vaultwarden's /admin is closed unless a deploy asks for it: the Caddyfile
# answers 404, and only enabled_vaultwarden_admin (off by default) leaves the
# two lines out of the copy on Hearth.
test_vaultwarden_admin_closed_by_default() {
  local root
  root="$(dirname "$SCRIPTS")"
  assert_contains "$root/services/hearth/caddy/Caddyfile" "@vaultwarden_admin path /admin /admin/*"
  assert_contains "$root/services/hearth/caddy/Caddyfile" "respond @vaultwarden_admin 404"
  assert_contains "$root/deploy/ansible-hearth/hearth-deploy.yml" "enabled_vaultwarden_admin | default(false) | bool"
  assert_contains "$root/.github/workflows/hearth-deploy.yml" "enabled_vaultwarden_admin:"
  assert_contains "$root/.github/workflows/hearth-deploy.yml" '-e enabled_vaultwarden_admin="$ENABLED_VAULTWARDEN_ADMIN"'
}

# Every site Hearth serves to browsers imports the (security_headers)
# snippet; the outpost-only blocks (finance, foundry) do not need it.
test_caddy_sites_import_security_headers() {
  local caddyfile host block
  caddyfile="$(dirname "$SCRIPTS")/services/hearth/caddy/Caddyfile"
  assert_contains "$caddyfile" "(security_headers) {"
  for host in auth vault portainer; do
    block="$(awk -v start="$host.huybrechts.xyz {" '$0 == start {on = 1} on {print} on && /^}/ {exit}' "$caddyfile")"
    [[ -n "$block" ]] || fail "no $host.huybrechts.xyz block in the Caddyfile"
    grep -qF "import security_headers" <<< "$block" || fail "$host.huybrechts.xyz does not import security_headers"
  done
}

# Forge's security headers: the Middleware and the HelmChartConfig entry
# point setting live in the shared tasks file (forge-init.yml and `32`), and
# `32` checks every Forge host: the list must match the ingress hosts.
test_forge_security_headers_cover_every_host() {
  local forge modules listed wanted
  forge="$(dirname "$SCRIPTS")/deploy/ansible-forge"
  modules="$(dirname "$SCRIPTS")/config/forge/modules"
  assert_contains "$forge/tasks/traefik.yml" "kind: Middleware"
  assert_contains "$forge/tasks/traefik.yml" "- {{ traefik_security_headers_middleware }}"
  assert_contains "$forge/vars/main.yml" "traefik_security_headers_middleware: kube-system-security-headers@kubernetescrd"
  assert_contains "$forge/forge-init.yml" "include_tasks: tasks/traefik.yml"
  assert_contains "$forge/forge-config.yml" "include_tasks: tasks/traefik.yml"
  assert_not_contains "$forge/forge-init.yml" "kind: HelmChartConfig"
  listed="$(sed -n '/^forge_public_hosts:/,/^$/s/^  - //p' "$forge/vars/main.yml" | sort)"
  wanted="$(grep -hoE '^ *(- )?host: [a-z.]+\.huybrechts\.xyz|^ *- [a-z.]+\.huybrechts\.xyz$' "$modules"/*.yaml \
    | grep -oE '[a-z.]+\.huybrechts\.xyz' | sort -u)"
  assert_eq "$listed" "$wanted" "forge_public_hosts vs the ingress hosts in config/forge/modules"
}

# A tag such as @v6 can be moved to other code by the action's owner, and
# the runs hold the deploy secrets: third-party actions are pinned by commit
# (Plan B step 28). Local actions (./.github/actions/...) need no pin.
test_actions_pinned_by_commit() {
  if grep -rnE '^[[:space:]#]*-?[[:space:]]*uses:[[:space:]]*[^.[:space:]]' "$WORKFLOWS" \
      | grep -vE 'uses:[[:space:]]*[^@[:space:]]+@[0-9a-f]{40} # v[0-9]+\.[0-9]+\.[0-9]+[[:space:]]*$' > "$T/found"; then
    fail "pin third-party actions as owner/name@<40-hex commit> # vX.Y.Z: $(cat "$T/found")"
  fi
}

# get.k3s.io serves the newest installer, whatever the release: every k3s
# install runs tasks/k3s-install.yml, pinned to the tag (Plan B step 29).
test_k3s_installer_pinned_to_the_release() {
  local deploy
  deploy="$(dirname "$SCRIPTS")/deploy"
  if grep -rn 'https://get\.k3s\.io' "$deploy" "$SCRIPTS" > "$T/found"; then
    fail "install k3s through tasks/k3s-install.yml, not get.k3s.io: $(cat "$T/found")"
  fi
  assert_contains "$deploy/ansible-forge/tasks/k3s-install.yml" \
    "https://raw.githubusercontent.com/k3s-io/k3s/{{ k3s_version | replace('+', '%2B') }}/install.sh"
}

test_hearth_deploy_prints_no_access_logs() {
  local playbook
  playbook="$(dirname "$SCRIPTS")/deploy/ansible-hearth/hearth-deploy.yml"
  assert_not_contains "$playbook" "docker logs haven-caddy-1"
  assert_not_contains "$playbook" "docker logs haven-authentik-server-1"
}

# The monthly repository check (Plan B step 32): borg check --verify-data,
# never --repair, on the first Sunday (cron days 1-7, the script tests for
# Sunday), its own Healthchecks.io check, and check-repo in 25 and 35.
test_borg_check_monthly_on_both_servers() {
  local root server suffix
  root="$(dirname "$SCRIPTS")"
  for server in hearth forge; do
    suffix=""; [[ $server == forge ]] && suffix="-forge"
    assert_contains "$root/deploy/ansible-$server/templates/borg-check.sh.j2" 'borg check --verify-data --show-rc --lock-wait 600 "$BORG_REPO"'
    if grep -E '^[[:space:]]*borg ' "$root/deploy/ansible-$server/templates/borg-check.sh.j2" | grep -q -- '--repair'; then
      fail "borg-check.sh must never run borg check --repair ($server)"
    fi
    assert_contains "$root/deploy/ansible-$server/templates/borg-check.sh.j2" '"$(date +%u)" != 7'
    assert_contains "$root/deploy/ansible-$server/templates/borg-check.sh.j2" "healthcheck_ping_url_borg_check"
    assert_contains "$root/deploy/ansible-$server/$server-config.yml" 'day: "1-7"'
    assert_contains "$root/deploy/ansible-$server/$server-config.yml" "scripts/borg-check.sh --if-sunday"
    assert_contains "$root/deploy/ansible-$server/$server-config.yml" ">> /var/log/haven-borg-check$suffix.log 2>&1"
    assert_contains "$root/scripts/lib/$server.sh" "CHECK_LOG=\"\$LOG_DIR/haven-borg-check$suffix.log\""
    assert_contains "$WORKFLOWS/workflows/$server-maintenance.yml" "          - check-repo"
    assert_contains "$WORKFLOWS/workflows/$server-config.yml" "HEALTHCHECK_PING_BORG_CHECK_${server^^}"
    assert_file "$root/scripts/$server/maintenance/check-repo.sh"
  done
}
