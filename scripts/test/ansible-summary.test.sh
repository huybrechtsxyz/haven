# shellcheck shell=bash
# Tests for scripts/ansible-summary.sh (the summary page of 25 and 35).
# Run by scripts/test/run.sh.

# A shortened ansible-playbook log: debug msgs as a list and as a string,
# a line that only mentions [summary] outside a string, and the recap.
ansible_log() {
  cat <<'EOF'
TASK [Report — before maintenance] *********************************************
ok: [10.0.0.1] => {
    "msg": [
        "Action: check",
        "[summary] Running kernel: 6.8.0-163-generic — up 6.1 days",
        "[summary] Pending updates: 2 (1 from the security origin)"
    ]
}

TASK [Report — container summary] **********************************************
ok: [10.0.0.1] => {
    "msg": "[summary] Containers: 7 of 7 running and healthy"
}

TASK [Report — node] ***********************************************************
ok: [10.0.0.1] => {
    "msg": [
        "[summary] Node forge: \"Ready\" at C:\\path"
    ]
}
# the word [summary] outside a JSON string is not a summary line

PLAY RECAP *********************************************************************
10.0.0.1                   : ok=13   changed=0    unreachable=0    failed=0    skipped=11   rescued=0    ignored=0
EOF
}

test_ansible_summary_lists_summary_lines_and_recap() {
  ansible_log | bash "$SCRIPTS/ansible-summary.sh" "hearth: check" 0 > "$T/summary"
  assert_content "$T/summary" '### hearth: check

- Running kernel: 6.8.0-163-generic — up 6.1 days
- Pending updates: 2 (1 from the security origin)
- Containers: 7 of 7 running and healthy
- Node forge: "Ready" at C:\path
- Ansible: ok=13 changed=0 unreachable=0 failed=0'
}

test_ansible_summary_marks_a_failed_run() {
  ansible_log | bash "$SCRIPTS/ansible-summary.sh" "forge: upgrade" 2 > "$T/summary"
  assert_contains "$T/summary" "### forge: upgrade"
  assert_contains "$T/summary" "- Containers: 7 of 7 running and healthy"
  assert_contains "$T/summary" "- **failed** (exit 2): see the log"
}

# A run that stopped before any report (SSH refused, a syntax error) still
# gets its heading and the failed line.
test_ansible_summary_without_summary_lines() {
  echo "ERROR! the playbook could not be found" \
    | bash "$SCRIPTS/ansible-summary.sh" "hearth: check" 4 > "$T/summary"
  assert_content "$T/summary" '### hearth: check

- **failed** (exit 4): see the log'
}
