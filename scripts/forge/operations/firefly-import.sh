#!/usr/bin/env bash
# =============================================================================
# Forge: run the Firefly import now, as the 04:00 CronJob does.
#
#   firefly-import.sh   (no arguments)
#
# Counts the statements in the haven-data folder import/firefly (with and
# without a .json of the same base name), starts a job from the CronJob
# firefly-importer-auto-import without its Healthchecks ping, waits up to 15
# minutes, and deletes the job again. The job (files/auto-import.sh in the
# chart) moves each imported statement and its .json to
# import/firefly-done/<time>/.
#
# The step summary gets counts only: file names can hold account numbers,
# and the importer's output descriptions and amounts, while this repository's
# Actions logs are public. The full output goes to
# /var/log/haven-firefly-import.log on Forge (root only).
#
# Stops: nothing. Changes: Firefly (the imported transactions) and the
# import folders. Undo: delete the transactions in Firefly; move the files
# back from import/firefly-done.
#
# Run by "36 - Forge - Operations" (.github/workflows/forge-operations.yml)
# through scripts/run-remote.sh.
# =============================================================================
set -euo pipefail

[[ -d "$FIREFLY_IMPORT_DIR" ]] \
  || die "$FIREFLY_IMPORT_DIR does not exist: is haven-data mounted? (35 check)"

section "the import folder (counts only)"
READY=0 ALONE=0
for f in "$FIREFLY_IMPORT_DIR"/*; do
  [[ -f "$f" && "$f" != *.json ]] || continue
  if [[ -f "${f%.*}.json" ]]; then READY=$((READY + 1)); else ALONE=$((ALONE + 1)); fi
done
summary "firefly-import: $READY statements with a .json, $ALONE without one (the importer skips those)"

JOB="firefly-import-$(date +%Y%m%d-%H%M%S)"
on_exit "kubectl delete job -n '$FIREFLY_NS' '$JOB' --ignore-not-found --wait=false >/dev/null"
section "job $JOB"
log "starting $JOB from cronjob/$FIREFLY_CRONJOB, without the Healthchecks ping"
kubectl create job "$JOB" --from="cronjob/$FIREFLY_CRONJOB" -n "$FIREFLY_NS" --dry-run=client -o json \
  | jq '.spec.template.spec.containers[0].env |= map(select(.name != "HC_PING_URL"))' \
  | kubectl apply -f - >/dev/null

STATE=""
for _ in $(seq 1 90); do
  STATE="$(kubectl get job "$JOB" -n "$FIREFLY_NS" \
    -o jsonpath='{.status.conditions[?(@.status=="True")].type}' 2>/dev/null || true)"
  case " $STATE " in *" Complete "* | *" Failed "*) break ;; esac
  sleep "${HAVEN_WAIT_SECONDS:-10}"
done

OUT="$(mktemp)"
on_exit "rm -f '$OUT'"
kubectl logs "job/$JOB" -n "$FIREFLY_NS" > "$OUT" 2>&1 || true
{
  echo "=== $(date -u +%Y-%m-%dT%H:%M:%SZ) $JOB (${STATE:-not finished})"
  cat "$OUT"
} >> "$FIREFLY_IMPORT_LOG"
chmod 600 "$FIREFLY_IMPORT_LOG"

# The wrapper's own lines (counts and folder names), then how much else.
sed -n 's/^haven-firefly-import: /[summary] firefly-import: /p' "$OUT"
OTHER="$(grep -vc '^haven-firefly-import: ' "$OUT" || true)"
summary "firefly-import: $OTHER lines of importer output, in $FIREFLY_IMPORT_LOG on Forge"

case " $STATE " in
  *" Complete "*) summary "firefly-import: job $JOB completed" ;;
  *" Failed "*) die "firefly-import: job $JOB failed: see the lines above and $FIREFLY_IMPORT_LOG on Forge" ;;
  *) die "firefly-import: job $JOB did not finish within 15 minutes" ;;
esac
