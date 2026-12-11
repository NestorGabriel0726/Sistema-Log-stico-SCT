#!/usr/bin/env bash
# Source-only helper for Beta in-app-only disposable Push windows.
# Validates local CI identity and installs an EXIT trap that restores
# fail-closed policy even when a suite aborts mid-window.
# Proves the disposable context is actually open/closed on the local endpoint.
# No hosted target, no credentials, no network beyond local psql.
set -euo pipefail
umask 077

beta_push_disposable_leave() {
  psql -Xqw -v ON_ERROR_STOP=1 -f supabase/ci/beta_push_disposable_disable.sql
  test "$(psql -XAtqw -v ON_ERROR_STOP=1 -c "SELECT (NOT push_enqueue_enabled AND NOT device_register_enabled)::int FROM sct_push_private.beta_policy WHERE singleton")" = 1
  test "$(psql -XAtqw -v ON_ERROR_STOP=1 -c 'SELECT circuit_open::int FROM sct_push_private.worker_control WHERE singleton')" = 1
  test "$(psql -XAtqw -v ON_ERROR_STOP=1 -c 'SELECT (run_id IS NULL AND run_until IS NULL)::int FROM sct_push_private.worker_control WHERE singleton')" = 1
  test "$(psql -XAtqw -v ON_ERROR_STOP=1 -c 'SELECT count(*) FROM sct_fid_private.allowlist')" = 0
  test "$(psql -XAtqw -v ON_ERROR_STOP=1 -c 'SELECT (NOT enabled)::int FROM sct_fid_private.control WHERE singleton')" = 1
  test "$(psql -XAtqw -v ON_ERROR_STOP=1 -c 'SELECT (sct_push_private.worker_acquire() IS NULL)::int')" = 1
}

# Optional proof-only fault: BETA_PUSH_ENTER_FAULT_STAGE=after_first_flip
# fails after the first real policy alteration and before open completes.
beta_push_disposable_enter() {
  test "${GITHUB_ACTIONS:-}" = true
  test "$(git rev-parse HEAD)" = "${GITHUB_SHA:?}"
  test "${PGHOST:-}" = "127.0.0.1"
  test "${PGPORT:-}" = "54322"
  test "${PGDATABASE:-}" = "postgres"
  test "${PGUSER:-}" = "postgres"
  trap beta_push_disposable_leave EXIT
  if [ "${BETA_PUSH_ENTER_FAULT_STAGE:-}" = "after_first_flip" ]; then
    psql -Xqw -v ON_ERROR_STOP=1 -c \
      "UPDATE sct_push_private.beta_policy SET push_enqueue_enabled = true WHERE singleton"
    test "$(psql -XAtqw -v ON_ERROR_STOP=1 -c 'SELECT push_enqueue_enabled::int FROM sct_push_private.beta_policy WHERE singleton')" = 1
    test "$(psql -XAtqw -v ON_ERROR_STOP=1 -c 'SELECT device_register_enabled::int FROM sct_push_private.beta_policy WHERE singleton')" = 0
    if [ -n "${BETA_PUSH_ENTER_FAULT_MARKER:-}" ]; then
      printf 'stage=after_first_flip\n' > "$BETA_PUSH_ENTER_FAULT_MARKER"
    fi
    return 43
  fi
  psql -Xqw -v ON_ERROR_STOP=1 -f supabase/ci/beta_push_disposable_enable.sql
  # Prove the controlled disposable window is really open before suites run.
  test "$(psql -XAtqw -v ON_ERROR_STOP=1 -c "SELECT (push_enqueue_enabled AND device_register_enabled)::int FROM sct_push_private.beta_policy WHERE singleton")" = 1
  test "$(psql -XAtqw -v ON_ERROR_STOP=1 -c 'SELECT (NOT circuit_open)::int FROM sct_push_private.worker_control WHERE singleton')" = 1
}
