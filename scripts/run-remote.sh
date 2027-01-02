#!/usr/bin/env bash
# =============================================================================
# Run one action script on Hearth or Forge. Runs on the GitHub runner (the
# run-remote action, .github/actions/run-remote) or here (the tests,
# scripts/test/run.sh, with --local).
#
#   run-remote.sh [--local] <hearth|forge> <script> [args...]
#
# Sends one bundle over SSH stdin, in this order:
#   1. set -euo pipefail, and an export for every name in REMOTE_EXPORT (the
#      secrets, read from this environment);
#   2. scripts/lib/common.sh and scripts/lib/<server>.sh;
#   3. the script.
# The remote shell reads all of stdin before it runs anything
# (bash -c 'eval "$(cat)"'), so the script cannot read the rest of itself
# from stdin, and a secret never appears on a command line (ps on the server
# shows only the arguments).
#
# Environment:
#   REMOTE_HOST     the server's address (not with --local)
#   REMOTE_USER     default root
#   SSH_KEY         default ~/.ssh/haven_ed25519 (written by hetzner-ssh-open)
#   REMOTE_EXPORT   names of the variables to send, separated by spaces
#
# --local runs the bundle here in a clean environment (PATH, HOME, the
# HAVEN_ROOT, HAVEN_ETC, HAVEN_LOG_DIR, HAVEN_MNT and HAVEN_WAIT_SECONDS paths and
# settings, and the TEST_*/FAKE_* variables of the tests only), so a test
# shows that a secret arrives through the bundle and nowhere else.
# =============================================================================
set -euo pipefail

LOCAL=false
if [[ "${1:-}" == "--local" ]]; then
  LOCAL=true
  shift
fi

SERVER="${1:?usage: run-remote.sh [--local] <hearth|forge> <script> [args...]}"
SCRIPT="${2:?usage: run-remote.sh [--local] <hearth|forge> <script> [args...]}"
shift 2

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
case "$SERVER" in
  hearth|forge) ;;
  *) echo "::error::unknown server '$SERVER' (hearth or forge)" >&2; exit 2 ;;
esac
[[ -f "$SCRIPT" ]] || { echo "::error::no such script: $SCRIPT" >&2; exit 2; }

ACTION="$(basename "$SCRIPT" .sh)"

bundle() {
  local name
  echo 'set -euo pipefail'
  for name in ${REMOTE_EXPORT:-}; do
    [[ "$name" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || { echo "::error::bad variable name '$name' in REMOTE_EXPORT" >&2; return 2; }
    [[ -n "${!name:-}" ]] || { echo "::error::$name is empty or not set" >&2; return 2; }
    printf 'export %s=%q\n' "$name" "${!name}"
  done
  printf 'HAVEN_SERVER=%q HAVEN_ACTION=%q\n' "$SERVER" "$ACTION"
  cat "$ROOT/lib/common.sh" "$ROOT/lib/$SERVER.sh" "$SCRIPT"
}

# Build the bundle first: an error in it must stop the run before SSH starts.
BUNDLE="$(bundle)"

if [[ "$LOCAL" == "true" ]]; then
  KEEP=(PATH="$PATH" HOME="$HOME")
  for name in $(compgen -e); do
    case "$name" in
      HAVEN_ROOT|HAVEN_ETC|HAVEN_LOG_DIR|HAVEN_MNT|HAVEN_WAIT_SECONDS|TEST_*|FAKE_*) KEEP+=("$name=${!name}") ;;
    esac
  done
  printf '%s\n' "$BUNDLE" | env -i "${KEEP[@]}" bash -c 'eval "$(cat)"' "haven-$ACTION" "$@"
  exit
fi

: "${REMOTE_HOST:?REMOTE_HOST is not set}"
REMOTE_CMD="bash -c 'eval \"\$(cat)\"' $(printf '%q ' "haven-$ACTION" "$@")"
printf '%s\n' "$BUNDLE" | ssh -i "${SSH_KEY:-$HOME/.ssh/haven_ed25519}" \
  -o StrictHostKeyChecking=no -o BatchMode=yes -o ServerAliveInterval=30 \
  "${REMOTE_USER:-root}@$REMOTE_HOST" "$REMOTE_CMD"
