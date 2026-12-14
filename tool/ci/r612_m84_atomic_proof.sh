#!/usr/bin/env bash
# Atomic apply/rollback fingerprint for M84 on a marked disposable database.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
source tool/ci/r612_m84_disposable_stack_guard.sh
r612_m84_resolve_db
r612_m84_assert_history_83
name="$SCT_M84_DB_CONTAINER"
test "$(r612_m84_db_at "SELECT to_regnamespace('sct_session_private') IS NULL")" = t
run_at() { docker exec "$name" psql -U supabase_admin -d postgres -v ON_ERROR_STOP=1 -Atc "$1"; }
run_file() { docker exec -i "$name" psql -U supabase_admin -d postgres -v ON_ERROR_STOP=1 -f - < "$1"; }
docker exec "$name" sh -c 'printf disposable > /tmp/sct-m84-disposable'
cleanup() {
  r612_m84_rollback_if_active
  docker exec "$name" rm -f /tmp/sct-m84-disposable /tmp/m84-pre-request.txt
}
trap cleanup EXIT
test "$(run_at "SELECT count(*)::text || '|' || max(version) FROM supabase_migrations.schema_migrations")" = "83|20261213005021"
fingerprint() {
  docker exec -i "$name" psql -U supabase_admin -d postgres -v ON_ERROR_STOP=1 -Atf - \
    < supabase/ci/r612_m84_catalog_fingerprint.sql | tr -d '\r\n'
}
before="$(fingerprint)"
prev="$(run_at "SELECT coalesce((SELECT split_part(cfg, '=', 2) FROM pg_roles r, unnest(coalesce(r.rolconfig, ARRAY[]::text[])) cfg WHERE r.rolname='authenticator' AND cfg LIKE 'pgrst.db_pre_request=%' LIMIT 1), '')")"
docker exec "$name" sh -c "printf '%s' '$prev' > /tmp/m84-pre-request.txt"
run_file supabase/ci/r612_m84_session_gate.sql
run_file supabase/ci/r612_m84_assert_gate_active.sql
mid="$(fingerprint)"
test "$before" != "$mid"
run_file supabase/ci/r612_m84_session_gate_test.sql
run_file supabase/ci/r612_m84_session_gate_rollback.sql
induced_before="$(fingerprint)"
if {
  echo "SELECT set_config('sct.m84.induced_abort', '1', false);"
  cat supabase/ci/r612_m84_session_gate.sql
} | docker exec -i "$name" psql -U supabase_admin -d postgres -v ON_ERROR_STOP=1 -f - 2>/dev/null; then
  echo "FAIL: induced abort should have failed" >&2
  exit 1
fi
induced_after="$(fingerprint)"
test "$induced_before" = "$induced_after"
after="$(fingerprint)"
test "$before" = "$after"
left="$(run_at "SELECT count(*) FROM pg_roles r, unnest(coalesce(r.rolconfig, ARRAY[]::text[])) cfg WHERE r.rolname='authenticator' AND cfg LIKE 'pgrst.db_pre_request=%'")"
if test -n "$prev"; then
  test "$left" = "1"
else
  test "$left" = "0"
fi
run_file supabase/ci/r612_m84_session_gate.sql
run_file supabase/ci/r612_m84_session_gate_rollback.sql
after2="$(fingerprint)"
test "$before" = "$after2"
docker exec "$name" sh -c 'rm -f /tmp/sct-m84-disposable && test ! -f /tmp/sct-m84-disposable'
if run_file supabase/ci/r612_m84_session_gate.sql; then
  echo "FAIL: apply without marker should have been refused" >&2
  exit 1
fi
docker exec "$name" sh -c 'printf disposable > /tmp/sct-m84-disposable'
echo "PASS: M84 atomic fingerprint, pre_request restore, idempotent reapply, marker guard"