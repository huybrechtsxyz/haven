#!/usr/bin/env bash
# =============================================================================
# ansible-summary.sh TITLE RC < ansible-playbook-output
#
# Writes the Markdown for a run's summary page ($GITHUB_STEP_SUMMARY) from an
# ansible-playbook log: a "### TITLE" heading, then every "[summary] ..."
# line the playbook printed (in a debug msg, so JSON-quoted in the log) as a
# list item, the PLAY RECAP counts, and a failed line when RC is not 0.
# The same "[summary]" lines as the server scripts (scripts/lib/common.sh
# summary), which the run-remote action collects the same way.
#
# Used by 25 - Hearth - Maintenance and 35 - Forge - Maintenance.
# =============================================================================
set -euo pipefail

TITLE="${1:?usage: ansible-summary.sh TITLE RC < log}"
RC="${2:?usage: ansible-summary.sh TITLE RC < log}"
LOG="$(cat)"

echo "### $TITLE"
echo
# "[summary] ..." inside a JSON string: undo the escaped quotes and
# backslashes Ansible's debug output adds.
printf '%s\n' "$LOG" \
  | grep -oE '"\[summary\] ([^"\\]|\\.)*"' \
  | sed -E 's/^"\[summary\] //; s/"$//; s/\\"/"/g; s/\\\\/\\/g; s/^/- /' || true
RECAP="$(printf '%s\n' "$LOG" | grep -E ' : ok=[0-9]+ ' | tail -n 1 \
  | grep -oE '(ok|changed|unreachable|failed)=[0-9]+' | paste -sd ' ' - || true)"
[[ -z "$RECAP" ]] || echo "- Ansible: $RECAP"
[[ "$RC" -eq 0 ]] || echo "- **failed** (exit $RC): see the log"
