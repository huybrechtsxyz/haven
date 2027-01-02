#!/bin/sh
# =============================================================================
# The Firefly import: run by the CronJob firefly-importer-auto-import (04:00)
# and by "36 - Forge - Operations" firefly-import, which starts a job from
# that CronJob. Mounted from a ConfigMap (templates/configmap.yaml).
#
# Imports every statement in $IMPORT_DIR (/import, the haven-data folder
# import/firefly) that has a .json of the same base name, with the Data
# Importer's own command. When the importer exits 0, each imported statement
# and its .json move to $DONE_DIR/<time>/ (/import-done, import/firefly-done)
# with the importer's output beside them, so the next run does not read them
# again. When it fails, nothing moves and the output goes to
# $DONE_DIR/failed-<time>/.
#
# Pings the Healthchecks check in HC_PING_URL (/start, then the exit code),
# when set; 36's run removes it, so a test does not count as the night's run.
#
# Its own lines start with "haven-firefly-import:" and hold counts and
# folder names only: 36 copies them to the public step summary. The
# importer's output can hold descriptions and amounts.
# =============================================================================
set -u

IN="${IMPORT_DIR:-/import}"
DONE="${DONE_DIR:-/import-done}"
OUT="${IMPORT_OUTPUT:-/tmp/import.log}"
TS="$(date +%Y-%m-%dT%H%M%S)"

say() { echo "haven-firefly-import: $*"; }

ping_hc() {
  [ -n "${HC_PING_URL:-}" ] || return 0
  php -r '@file_get_contents($argv[1], false, stream_context_create(["http" => ["timeout" => 10]]));' \
    "$HC_PING_URL$1" || true
}

# statements: prints every file in $IN (not a .json) that has a .json of the
# same base name: report.csv with report.json.
statements() {
  for s in "$IN"/*; do
    [ -f "$s" ] || continue
    case "$s" in *.json) continue ;; esac
    [ -f "${s%.*}.json" ] && echo "$s"
  done
  return 0
}

ping_hc /start
n="$(statements | wc -l | tr -d ' ')"
say "$n statements with a .json"

php artisan importer:auto-import "$IN" > "$OUT" 2>&1
rc=$?
cat "$OUT"
say "the importer exited $rc"

if [ "$rc" -eq 0 ] && [ "$n" -gt 0 ]; then
  mkdir -p "$DONE/$TS"
  moved=0
  statements > "$OUT.list"
  while IFS= read -r s; do
    mv "$s" "$DONE/$TS/" && moved=$((moved + 1))
    j="${s%.*}.json"
    [ -f "$j" ] && mv "$j" "$DONE/$TS/"
  done < "$OUT.list"
  cp "$OUT" "$DONE/$TS/import.log"
  say "$moved statements moved to firefly-done/$TS"
elif [ "$rc" -ne 0 ]; then
  mkdir -p "$DONE/failed-$TS"
  cp "$OUT" "$DONE/failed-$TS/import.log"
  say "nothing moved: the importer's output is in firefly-done/failed-$TS/import.log"
fi

ping_hc "/$rc"
exit "$rc"
