# shellcheck shell=bash
# Tests for scripts/run-remote.sh (the bundle the run-remote action sends).
# Run by scripts/test/run.sh.

# A script that reports what it received.
_probe() {
  cat > "$T/probe.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s' "$BORG_PASSPHRASE" > "$TEST_OUT/passphrase"
printf '%s\n' "$@" > "$TEST_OUT/args"
echo "$HAVEN_SERVER $HAVEN_ACTION $0" > "$TEST_OUT/names"
cat > "$TEST_OUT/stdin"
echo "${UNRELATED:-unset}" > "$TEST_OUT/unrelated"
log "hello"
EOF
}

test_run_remote_sends_secrets_args_and_libs() {
  _probe
  export TEST_OUT="$T" UNRELATED=leak
  local secret
  secret='pa ss $(touch '"$T"'/pwned) `id` "q" '"'s'"' \ end'$'\n''line2'
  BORG_PASSPHRASE="$secret" BORG_REPO=repo REMOTE_EXPORT="BORG_PASSPHRASE BORG_REPO" \
    remote hearth "$T/probe.sh" "restore-database" "two words" '$HOME' > "$T/stdout"
  assert_content "$T/passphrase" "$secret"
  assert_missing "$T/pwned"
  assert_content "$T/args" 'restore-database
two words
$HOME'
  assert_content "$T/names" "hearth probe haven-probe"
  assert_content "$T/stdin" ""
  assert_content "$T/unrelated" "unset"
  assert_contains "$T/stdout" "hearth probe — hello"
}

test_run_remote_forge_gets_the_forge_lib() {
  cat > "$T/probe.sh" <<'EOF'
declare -F scale_down >/dev/null && echo forge-lib
declare -F compose >/dev/null && echo hearth-lib || true
EOF
  assert_eq "$(remote forge "$T/probe.sh")" forge-lib
}

test_run_remote_stops_before_running_when_a_secret_is_missing() {
  echo 'touch "$TEST_OUT/ran"' > "$T/probe.sh"
  export TEST_OUT="$T"
  unset BORG_PASSPHRASE
  REMOTE_EXPORT="BORG_PASSPHRASE" assert_fails remote hearth "$T/probe.sh"
  assert_contains "$T/failed" "BORG_PASSPHRASE is empty or not set"
  assert_missing "$T/ran"
  REMOTE_EXPORT='BAD;NAME' assert_fails remote hearth "$T/probe.sh"
  assert_contains "$T/failed" "bad variable name"
  assert_missing "$T/ran"
}

test_run_remote_refuses_unknown_server_and_script() {
  echo 'true' > "$T/probe.sh"
  assert_fails remote moon "$T/probe.sh"
  assert_contains "$T/failed" "unknown server 'moon'"
  assert_fails remote hearth "$T/nothing.sh"
  assert_contains "$T/failed" "no such script"
}

test_run_remote_keeps_the_exit_code_and_stops_on_errors() {
  printf 'false\necho "after false" > "$TEST_OUT/after"\n' > "$T/probe.sh"
  export TEST_OUT="$T"
  local rc=0
  remote hearth "$T/probe.sh" || rc=$?
  assert_eq "$rc" 1 "set -e stops the script"
  assert_missing "$T/after"
  echo 'exit 3' > "$T/probe.sh"
  rc=0
  remote hearth "$T/probe.sh" || rc=$?
  assert_eq "$rc" 3 "exit code"
}
