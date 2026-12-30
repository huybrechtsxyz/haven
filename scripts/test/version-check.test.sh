# shellcheck shell=bash
# Tests for scripts/version-check.py (05 - Versions - Check). No registry is
# asked: VERSION_CHECK_TAGS gives every lookup its tags. Needs python with
# PyYAML ("python", not the python3 stand-in in fakes/). Run by run.sh.

# A small repository: one pinned image, one pinned chart (HTTP), one OCI
# chart, k3s, one module image, the Portainer agent, three CLIs in
# VERSIONS.env; and its pins as `strata version show prd --output json`
# writes them.
version_repo() {
  python -c 'import yaml' 2>/dev/null || skip "python with PyYAML is not installed"
  mkdir -p "$T/repo/config/forge/modules" "$T/repo/deploy/ansible-forge/vars"
  cat > "$T/repo/config/versions.yaml" <<'EOF'
spec:
  pins:
    charts:
      gatus:
        version: 1.5.0
        available: 1.6.0
EOF
  cat > "$T/repo/config/forge/modules/gatus.yaml" <<'EOF'
meta: {name: gatus}
spec:
  source: {chart_repository: https://charts.example/, chart_name: gatus}
EOF
  cat > "$T/repo/config/forge/modules/homarr.yaml" <<'EOF'
meta: {name: homarr}
spec:
  source: {chart_repository: oci://ghcr.io/homarr-labs/charts, chart_name: homarr}
EOF
  cat > "$T/repo/config/forge/modules/kavita.yaml" <<'EOF'
meta: {name: kavita}
spec:
  configuration:
    image: {repository: lscr.io/linuxserver/kavita, tag: v0.9.2-ls137}
EOF
  echo 'portainer_agent_image: portainer/agent:2.45.6' > "$T/repo/deploy/ansible-forge/vars/main.yml"
  printf '%s\n' '# tools' 'HAVEN_VERSION=1.0.0' 'STRATA_VERSION=2.21.1' 'PYTHON_VERSION=3.13' \
    'HELM_VERSION=4.3.2' 'ANSIBLE_CORE_VERSION=2.22.0' > "$T/repo/VERSIONS.env"
  cat > "$T/pins.json" <<'EOF'
{"data": {"pins": [
  {"category": "images", "target": "db", "version": "docker.io/library/postgres:16.16-alpine", "status": "current"},
  {"category": "charts", "target": "gatus", "version": "1.5.0", "status": "current"},
  {"category": "charts", "target": "homarr", "version": "8.47.1", "status": "held"},
  {"category": "artifacts", "target": "k3s", "version": "v1.37.4-k3s1", "status": "current"}
]}}
EOF
}

# tags KEY=JSON...: the fixture file every lookup reads.
tags() {
  local sep="" pair
  {
    printf '{'
    for pair in "$@"; do printf '%s"%s": %s' "$sep" "${pair%%=*}" "${pair#*=}"; sep=", "; done
    printf '}\n'
  } > "$T/tags.json"
}

version_check() {
  VERSION_CHECK_TAGS="$T/tags.json" python "$SCRIPTS/version-check.py" --pins "$T/pins.json" --root "$T/repo"
}

all_tags() {
  tags \
    'image docker.io/library/postgres=["16.16-alpine","16.17-alpine","16.17","17.8-alpine","18.0-alpine","19beta1-alpine","16.18-alpine3.22","latest"]' \
    'chart https://charts.example/index.yaml gatus=["1.5.0","1.6.0"]' \
    'image ghcr.io/homarr-labs/charts/homarr=["8.47.1","9.0.0"]' \
    'github k3s-io/k3s=["v1.37.4-k3s1","v1.37.6-k3s1","v1.38.1-k3s1"]' \
    'image lscr.io/linuxserver/kavita=["v0.9.2-ls137","v0.9.2-ls140","v0.10.0-ls1","latest","nightly"]' \
    'image docker.io/portainer/agent=["2.45.6","2.45.6-alpine"]' \
    'github huybrechtsxyz/strata=["v2.21.1","v2.22.0","v2.21.0"]' \
    'github helm/helm=["v4.3.2","v3.22.2","v4.3.1"]' \
    'pypi ansible-core=["2.22.0","2.22.1rc1","2.21.7","2.23.0b1"]'
}

test_version_check_reports_line_major_and_newest() {
  version_repo
  all_tags
  version_check > "$T/report"
  # postgres: 16.17-alpine in its line (16), 18.0-alpine newest; 16.17 (no
  # -alpine), 19beta1 and 16.18-alpine3.22 have another shape.
  assert_contains "$T/report" '| ⬆ db | pin images | `16.16-alpine` | **16.17-alpine** | **16.17-alpine** | **18.0-alpine** |  |'
  # 1.6.0 is a new minor, not in the 1.5 line.
  assert_contains "$T/report" '| ↗ gatus | pin charts | `1.5.0` | — | **1.6.0** | **1.6.0** | available: 1.6.0 |'
  assert_contains "$T/report" '| ↗ homarr | pin charts | `8.47.1` | — | — | **9.0.0** | held |'
  assert_contains "$T/report" '| ⬆ k3s | pin artifacts | `v1.37.4-k3s1` | **v1.37.6-k3s1** | **v1.38.1-k3s1** | **v1.38.1-k3s1** |  |'
  assert_contains "$T/report" '| ⬆ kavita | module configuration/image | `v0.9.2-ls137` | **v0.9.2-ls140** | **v0.10.0-ls1** | **v0.10.0-ls1** |  |'
  assert_contains "$T/report" '| ✓ portainer-agent | vars portainer_agent_image | `2.45.6` | — | — | — |  |'
  # CLIs: the release tag's v is stripped; Helm 3 is older, not newer; an
  # ansible-core rc or beta has another shape. Python and HAVEN_VERSION
  # are not checked.
  assert_contains "$T/report" '| ↗ strata | VERSIONS.env STRATA_VERSION | `2.21.1` | — | **2.22.0** | **2.22.0** |  |'
  assert_contains "$T/report" '| ✓ helm | VERSIONS.env HELM_VERSION | `4.3.2` | — | — | — |  |'
  assert_contains "$T/report" '| ✓ ansible-core | VERSIONS.env ANSIBLE_CORE_VERSION | `2.22.0` | — | — | — |  |'
  assert_not_contains "$T/report" 'PYTHON_VERSION'
  assert_not_contains "$T/report" 'HAVEN_VERSION'
  assert_contains "$T/report" "9 components: 3 current (✓), 3 with a newer release in their line (⬆), 3 only with a newer minor or major (↗)."
}

# A registry that does not answer: the row says so, the run fails after the
# whole report.
test_version_check_fails_after_a_failed_lookup() {
  version_repo
  all_tags
  sed -i 's|"image lscr.io/linuxserver/kavita": \[[^]]*\]|"image lscr.io/linuxserver/kavita": "HTTPError: 503"|' "$T/tags.json"
  assert_fails version_check
  assert_contains "$T/failed" '| ? kavita | module configuration/image | `v0.9.2-ls137` | — | — | — | lookup failed: HTTPError: 503 |'
  assert_contains "$T/failed" "**1 lookups failed**"
  assert_contains "$T/failed" "| ✓ portainer-agent |"
  assert_contains "$T/failed" "::error::kavita: lookup failed (HTTPError: 503)"
}
