#!/usr/bin/env bash
# =============================================================================
# branch-guard.sh: may this workflow run? Called by .github/actions/branch-guard,
# the first step of every server workflow. Reads (from env, never from the
# command line):
#
#   RUNNING           the branch the workflow runs on (github.ref_name)
#   CONFIRMED         the workflow's `branch` input
#   EVENT             github.event_name
#   ACTION            the action this run does (optional)
#   SCHEDULED_ACTION  the one action a scheduled run may do (optional; empty:
#                     the workflow refuses scheduled runs)
#
# A started-by-hand run: never from main, the `branch` input never main and
# the same as the running branch (main requires pull requests: what runs on
# a server is a branch under review).
# A scheduled run (GitHub runs those on main only): only when the workflow
# allows one, and only its SCHEDULED_ACTION (25 and 35: check, which changes
# nothing).
# =============================================================================
set -euo pipefail

RUNNING="${RUNNING:-}"
CONFIRMED="${CONFIRMED:-}"
EVENT="${EVENT:-}"
ACTION="${ACTION:-}"
SCHEDULED_ACTION="${SCHEDULED_ACTION:-}"

if [[ "$EVENT" == "schedule" ]]; then
  if [[ -z "$SCHEDULED_ACTION" ]]; then
    echo "::error::This workflow does not run on a schedule."
    exit 1
  fi
  if [[ "$ACTION" != "$SCHEDULED_ACTION" ]]; then
    echo "::error::A scheduled run may only do '$SCHEDULED_ACTION' (got '$ACTION')."
    exit 1
  fi
  echo "Scheduled $ACTION from $RUNNING."
  exit 0
fi

if [[ "$RUNNING" == "main" ]]; then
  echo "::error::Running from 'main' is blocked. Use a feature branch."
  exit 1
fi
if [[ "$CONFIRMED" == "main" ]]; then
  echo "::error::The branch input cannot be 'main'. Use a feature branch."
  exit 1
fi
if [[ "$CONFIRMED" != "$RUNNING" ]]; then
  echo "::error::The branch input '$CONFIRMED' does not match the running branch '$RUNNING'. Run from the right branch."
  exit 1
fi
echo "Running from $RUNNING."
