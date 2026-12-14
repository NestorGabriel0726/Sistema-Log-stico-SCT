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
docker exec "$SCT_M84_DB_CONTAINER" sh -c 'printf disposable > /tmp/sct-m84-disposable'
prev="$(r612_m84_db_at "SELECT coalesce((SELECT split_part(cfg, '=', 2) FROM pg_roles r, unnest(coalesce(r.rolconfig, ARRAY[]::text[])) cfg WHERE r.rolname='authenticator' AND cfg LIKE 'pgrst.db_pre_request=%' LIMIT 1), '')")"
docker exec "$SCT_M84_DB_CONTAINER" sh -c "printf '%s' '$prev' > /tmp/m84-pre-request.txt"
if test "$mode" = apply; then
  r612_m84_db_file supabase/ci/r612_m84_session_gate.sql
  r612_m84_db_file supabase/ci/r612_m84_assert_gate_active.sql
else
  r612_m84_db_file supabase/ci/r612_m84_session_gate_rollback.sql
  test "$(r612_m84_db_at "SELECT EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'sct_reject_revoked_session')")" = f
fi
echo "PASS: M84 capture toggle $mode"