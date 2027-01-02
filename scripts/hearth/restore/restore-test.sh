#!/usr/bin/env bash
# =============================================================================
# Hearth: test that a Borg archive restores (Plan B step 33).
#
#   restore-test.sh [-] [archive|latest]
#
# Stops:   nothing.
# Changes: nothing live. The archive's files go into a restore folder (0700,
#          removed when the script ends); the Authentik dump goes straight
#          from Borg into a throwaway Postgres container
#          (haven-restore-test-authentik: the live authentik-db's image, no
#          network, no volume), removed when the script ends, also after a
#          failure.
# Checks:  the configuration and key files are in the archive; Vaultwarden's
#          database passes integrity_check and has users and items;
#          Authentik's dump loads with the two expected ERROR lines and has
#          users. The live counts are shown next to the restored ones (a
#          day's difference is normal). Fails when a check fails.
# Undo:    nothing to undo.
# Run by "24 - Hearth - Restore" (by hand, and quarterly from main) through
# scripts/run-remote.sh.
# =============================================================================
set -euo pipefail

borg_env
ARCHIVE="$(borg_archive "${2:-latest}" hearth)"
restore_dir
archive_contents
summary "restore test of $ARCHIVE into throwaway copies"

section "files"
hearth_test_files
section "vaultwarden"
hearth_test_vaultwarden
section "authentik"
hearth_test_authentik
rt_result
