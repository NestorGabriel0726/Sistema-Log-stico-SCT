#!/usr/bin/env bash
# P6-C: injected faults around the same Realtime open/restore SQL path.
# Scenarios: partial open, after open before suite end, mid-window after enabled.
set -euo pipefail
umask 077
test "${GITHUB_ACTIONS:-}" = true
test "${SCT_BETA_INAPP_ONLY:-}" = "1"
test "$(git rev-parse HEAD)" = "${GITHUB_SHA:?}"
export PGHOST=127.0.0.1 PGPORT=54322 PGDATABASE=postgres PGUSER=postgres PGPASSWORD=postgres

enable_sql() {
  psql -Xqw -v ON_ERROR_STOP=1 <<'SQL'
UPDATE sct_push_private.beta_policy
   SET push_enqueue_enabled = true, device_register_enabled = true
 WHERE singleton;
UPDATE sct_push_private.worker_control
   SET circuit_open = false, opened_at = NULL
 WHERE singleton AND circuit_open;
SQL
}

restore_sql() {
  psql -Xqw -v ON_ERROR_STOP=1 -f supabase/ci/beta_push_disposable_disable.sql
}

assert_open() {
  test "$(psql -XAtqw -v ON_ERROR_STOP=1 -c "SELECT (push_enqueue_enabled AND device_register_enabled)::int FROM sct_push_private.beta_policy WHERE singleton")" = 1
  test "$(psql -XAtqw -v ON_ERROR_STOP=1 -c 'SELECT (NOT circuit_open)::int FROM sct_push_private.worker_control WHERE singleton')" = 1
}

run_scenario() {
  local name="$1" inject="$2"
  local rc=0
  # Fail-closed before each scenario.
  restore_sql
  bash tool/ci/beta_push_failclosed_verify.sh >/dev/null
  set +e
  (
    set -euo pipefail
    # try/finally covers open + validation + use (P6-A).
    enable_sql
    case "$inject" in
      partial)
        # Partial: flip only enqueue, leave register disabled, then fault.
        psql -Xqw -v ON_ERROR_STOP=1 -c \
          "UPDATE sct_push_private.beta_policy SET device_register_enabled = false WHERE singleton"
        false
        ;;
      after_open)
        assert_open
        false
        ;;
      mid_window)
        assert_open
        # Controls enabled mid-window; deliberate fault after open proof.
        false
        ;;
      *)
        echo "unknown inject=$inject" >&2
        exit 99
        ;;
    esac
  )
  rc=$?
  set -e
  # Always restore with the same mechanism as Realtime finally.
  restore_sql
  test "$rc" -ne 0
  # Independent verification after restore (P6-B).
  bash tool/ci/beta_push_failclosed_verify.sh >/dev/null
  echo "PASS: Beta Realtime fail-closed fault scenario=$name preserved error and restored"
}

run_scenario partial_open partial
run_scenario after_open_before_suite after_open
run_scenario mid_window_after_enabled mid_window
# Complementary bash proof only — Dart finally scenarios are the primary P6 path.
echo 'PASS: Beta Realtime injected-fault fail-closed proofs'
