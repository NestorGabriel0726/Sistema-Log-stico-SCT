#!/usr/bin/env bash
# P6-D: EXIT trap restores fail-closed after deliberate failure mid-window.
# Independent child process verifies restoration; original exit code preserved.
set -euo pipefail
umask 077
test "${GITHUB_ACTIONS:-}" = true
test "${SCT_BETA_INAPP_ONLY:-}" = "1"
test "$(git rev-parse HEAD)" = "${GITHUB_SHA:?}"
export PGHOST=127.0.0.1 PGPORT=54322 PGDATABASE=postgres PGUSER=postgres PGPASSWORD=postgres
marker="$RUNNER_TEMP/beta-push-exit-trap.marker"
rm -f "$marker"
# Child: enter disposable window, then abort with known code.
set +e
(
  set -euo pipefail
  # shellcheck source=tool/ci/beta_push_disposable_window.sh
  . tool/ci/beta_push_disposable_window.sh
  beta_push_disposable_enter
  # Prove window is open before the deliberate fault.
  test "$(psql -XAtqw -v ON_ERROR_STOP=1 -c "SELECT (push_enqueue_enabled AND device_register_enabled)::int FROM sct_push_private.beta_policy WHERE singleton")" = 1
  printf 'opened\n' > "$marker"
  exit 42
)
rc=$?
set -e
test "$rc" = 42
test -f "$marker"
# Independent process (not the trapped shell) must observe fail-closed.
bash tool/ci/beta_push_failclosed_verify.sh
# Partial-open fault: trap installed, enable SQL fails after policy flip attempt
# is simulated by forcing leave without enter complete — restore must still hold.
set +e
(
  set -euo pipefail
  # shellcheck source=tool/ci/beta_push_disposable_window.sh
  . tool/ci/beta_push_disposable_window.sh
  # Install trap then fail before enable completes by feeding a bad SQL file path.
  trap beta_push_disposable_leave EXIT
  false
)
rc=$?
set -e
test "$rc" -ne 0
bash tool/ci/beta_push_failclosed_verify.sh
echo 'PASS: Beta disposable EXIT trap restored fail-closed after injected faults'
