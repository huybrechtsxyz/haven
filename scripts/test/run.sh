#!/usr/bin/env bash
# =============================================================================
# Tests for scripts/lib, scripts/run-remote.sh and the action scripts under
# scripts/hearth and scripts/forge. Nothing here touches a server: borg,
# docker and kubectl are stand-ins (scripts/test/fakes), and every path lives
# in a temporary HAVEN_ROOT.
#
#   scripts/test/run.sh [NAME-PATTERN]
#
# Every function test_* in scripts/test/*.test.sh runs in its own subshell,
# with set -e, a new temporary folder and these variables:
#   T                   the test's temporary folder
#   HAVEN_ROOT          $T/root (the server's /opt/haven)
#   TEST_LOG            $T/calls: every stand-in call, one per line
#   FAKE_BORG_ARCHIVES  $T/archives/<archive>/<paths>: what borg extract gives
#   HAVEN_WAIT_SECONDS  0 (no sleeping in wait loops)
# A test that needs a tool this machine lacks (jq) calls skip; with
# REQUIRE_ALL=1 (ci-build) a skipped test fails.
# =============================================================================
set -uo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPTS="$(dirname "$TEST_DIR")"
PATTERN="${1:-}"
export PATH="$TEST_DIR/fakes:$PATH"

# ---------------------------------------------------------------------------
# Helpers for the tests
# ---------------------------------------------------------------------------

fail() { echo "FAIL: $*" >&2; exit 1; }
skip() { echo "SKIP: $*" >&2; exit 77; }
need() { command -v "$1" >/dev/null 2>&1 || skip "$1 is not installed"; }

assert_eq() { [[ "$1" == "$2" ]] || fail "${3:-values differ}: expected [$2], got [$1]"; }
assert_file() { [[ -f "$1" ]] || fail "missing file $1"; }
assert_dir() { [[ -d "$1" ]] || fail "missing folder $1"; }
assert_missing() { [[ ! -e "$1" ]] || fail "should not exist: $1"; }
assert_content() { assert_file "$1"; assert_eq "$(cat "$1")" "$2" "content of $1"; }
assert_contains() { grep -qF -- "$2" "$1" || fail "$1 does not contain [$2]"; }
assert_not_contains() { ! grep -qF -- "$2" "$1" || fail "$1 contains [$2]"; }
# Windows (Git Bash) has no Unix modes: checked on Linux (ci-build) only.
assert_mode() {
  [[ "$(uname -o)" == "Msys" ]] && return 0
  assert_eq "$(stat -c %a "$1")" "$2" "mode of $1"
}

# assert_fails CMD...: CMD must exit non-zero; its output goes to $T/failed.
assert_fails() {
  local rc=0
  ( "$@" ) > "$T/failed" 2>&1 || rc=$?
  [[ $rc -ne 0 ]] || fail "should have failed: $*"
}

# load SERVER: the libs, as run-remote.sh sends them, in this shell.
load() {
  # shellcheck disable=SC2034 # read by common.sh
  HAVEN_SERVER="$1" HAVEN_ACTION=test
  # shellcheck source=/dev/null
  source "$SCRIPTS/lib/common.sh"
  # shellcheck source=/dev/null
  source "$SCRIPTS/lib/$1.sh"
}

# remote SERVER SCRIPT ARGS...: run-remote.sh --local.
remote() { bash "$SCRIPTS/run-remote.sh" --local "$@"; }

# archive NAME PATH CONTENT: puts a file in a fake Borg archive.
archive() {
  mkdir -p "$(dirname "$FAKE_BORG_ARCHIVES/$1/$2")"
  printf '%s' "$3" > "$FAKE_BORG_ARCHIVES/$1/$2"
}

# live PATH CONTENT: puts a file on the fake server.
live() {
  mkdir -p "$(dirname "$1")"
  printf '%s' "$2" > "$1"
}

# ---------------------------------------------------------------------------
# Runner
# ---------------------------------------------------------------------------

for file in "$TEST_DIR"/*.test.sh; do
  # shellcheck source=/dev/null
  source "$file"
done

PASSED=0 FAILED=0 SKIPPED=0
FAILURES=()
WORK_ROOT="$(mktemp -d)"
trap 'rm -rf "$WORK_ROOT"' EXIT

for test in $(declare -F | awk '{print $3}' | grep '^test_' | sort); do
  [[ -z "$PATTERN" || "$test" == *$PATTERN* ]] || continue
  T="$WORK_ROOT/$test"
  mkdir -p "$T/root" "$T/archives"
  rc=0
  (
    export T HAVEN_ROOT="$T/root" TEST_LOG="$T/calls" FAKE_BORG_ARCHIVES="$T/archives" HAVEN_WAIT_SECONDS=0
    cd "$T"
    set -e
    "$test"
  ) > "$T/out" 2>&1 || rc=$?
  case "$rc" in
    0) PASSED=$((PASSED + 1)); echo "ok    $test" ;;
    77)
      if [[ "${REQUIRE_ALL:-0}" == "1" ]]; then
        FAILED=$((FAILED + 1)); FAILURES+=("$test"); echo "FAIL  $test (skipped, REQUIRE_ALL=1)"
      else
        SKIPPED=$((SKIPPED + 1)); echo "skip  $test ($(grep -m1 '^SKIP:' "$T/out" | cut -c7-))"
      fi
      ;;
    *)
      FAILED=$((FAILED + 1)); FAILURES+=("$test"); echo "FAIL  $test"
      sed 's/^/      /' "$T/out"
      ;;
  esac
done

echo
echo "$PASSED passed, $FAILED failed, $SKIPPED skipped"
[[ $FAILED -eq 0 ]] || { echo "failed: ${FAILURES[*]}"; exit 1; }
[[ $PASSED -gt 0 ]] || { echo "no test ran"; exit 1; }
