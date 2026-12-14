#!/usr/bin/env bash
# Apply or rollback M84 candidate on the disposable CI database (54322).
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
mode="${1:-}"
test "$mode" = apply -o "$mode" = rollback
test "${GITHUB_ACTIONS:-}" = true
# shellcheck disable=SC1091
source tool/ci/r612_m84_disposable_stack_guard.sh
export PGPORT=54322
export SCT_M84_ALLOW_RESTORE_TARGET=1
r612_m84_resolve_db
r612_m84_assert_history_83
if test "$mode" = apply; then
  test "$(r612_m84_db_at "SELECT to_regnamespace('sct_session_private') IS NULL")" = t
  docker exec "$SCT_M84_DB_CONTAINER" sh -c 'printf disposable > /tmp/sct-m84-disposable'
  # A failed post-apply assertion must not strand an active candidate.
  cleanup_failed_apply() {
    local status=$?
    if test "$status" != 0; then
      r612_m84_rollback_if_active
      docker exec "$SCT_M84_DB_CONTAINER" rm -f /tmp/sct-m84-disposable
    fi
    exit "$status"
  }
  trap cleanup_failed_apply EXIT
  r612_m84_db_file supabase/ci/r612_m84_session_gate.sql
  r612_m84_db_file supabase/ci/r612_m84_assert_gate_active.sql
  trap - EXIT
else
  r612_m84_db_file supabase/ci/r612_m84_session_gate_rollback.sql
  test "$(r612_m84_db_at "SELECT to_regnamespace('sct_session_private') IS NULL")" = t
  docker exec "$SCT_M84_DB_CONTAINER" rm -f /tmp/sct-m84-disposable
fi
echo "PASS: M84 capture toggle $mode"