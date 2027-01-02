# shellcheck shell=bash
# Tests for scripts/branch-guard.sh (.github/actions/branch-guard).
# Run by scripts/test/run.sh.

# guard VAR=value...: runs branch-guard.sh with only these variables set.
guard() {
  env -i PATH="$PATH" "$@" bash "$SCRIPTS/branch-guard.sh" 2>&1
}

test_branch_guard_passes_a_run_from_its_own_branch() {
  guard RUNNING=infra CONFIRMED=infra EVENT=workflow_dispatch > "$T/guard"
  assert_contains "$T/guard" "Running from infra."
}

test_branch_guard_refuses_main() {
  assert_fails guard RUNNING=main CONFIRMED=main EVENT=workflow_dispatch
  assert_contains "$T/failed" "Running from 'main' is blocked"
}

test_branch_guard_refuses_main_as_input() {
  assert_fails guard RUNNING=infra CONFIRMED=main EVENT=workflow_dispatch
  assert_contains "$T/failed" "The branch input cannot be 'main'"
}

test_branch_guard_refuses_another_branch() {
  assert_fails guard RUNNING=infra CONFIRMED=deploy EVENT=workflow_dispatch
  assert_contains "$T/failed" "does not match the running branch"
}

# The scheduled check of 25 and 35: from main, report only.
test_branch_guard_passes_the_scheduled_check() {
  guard RUNNING=main EVENT=schedule ACTION=check SCHEDULED_ACTION=check > "$T/guard"
  assert_contains "$T/guard" "Scheduled check from main."
}

test_branch_guard_refuses_another_action_on_a_schedule() {
  assert_fails guard RUNNING=main EVENT=schedule ACTION=upgrade-reboot SCHEDULED_ACTION=check
  assert_contains "$T/failed" "A scheduled run may only do 'check'"
}

# Every workflow but 25 and 35 passes no scheduled_action.
test_branch_guard_refuses_a_schedule_the_workflow_does_not_allow() {
  assert_fails guard RUNNING=main EVENT=schedule ACTION=check
  assert_contains "$T/failed" "does not run on a schedule"
}

# Allowing the scheduled check does not open main to a run started by hand.
test_branch_guard_refuses_main_by_hand_when_a_schedule_is_allowed() {
  assert_fails guard RUNNING=main CONFIRMED=main EVENT=workflow_dispatch ACTION=check SCHEDULED_ACTION=check
  assert_contains "$T/failed" "Running from 'main' is blocked"
}

# Only 25 and 35 may run on a schedule, and only check; and 05, which
# touches no server and reads no secret.
test_workflows_schedule_only_the_maintenance_check() {
  local file
  while IFS= read -r file; do
    case "$(basename "$file")" in
      hearth-maintenance.yml | forge-maintenance.yml)
        grep -qF 'scheduled_action: check' "$file" || fail "$file runs on a schedule without scheduled_action: check" ;;
      hearth-restore.yml | forge-restore.yml)
        grep -qF 'scheduled_action: restore-test' "$file" || fail "$file runs on a schedule without scheduled_action: restore-test"
        grep -qF "ACTION: \${{ github.event_name == 'schedule' && 'restore-test' || inputs.action }}" "$file" ||
          fail "$file: a scheduled run must be restore-test" ;;
      versions-check.yml)
        if grep -nE 'secrets\.|hetzner-ssh|run-remote|environment:' "$file" > "$T/found"; then
          fail "$file runs on a schedule from main and must touch no server: $(cat "$T/found")"
        fi ;;
      *) fail "$file runs on a schedule: only 25 and 35 (check), 24 and 34 (restore-test) and 05 may" ;;
    esac
  done < <(grep -lE '^\s+schedule:' "$(dirname "$SCRIPTS")"/.github/workflows/*.yml)
}
