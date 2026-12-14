#!/usr/bin/env bash
# Full local stack (Kong/Auth/PostgREST/Storage/Realtime) proof with M84.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
test "${GITHUB_ACTIONS:-}" = true -o "${SCT_M84_INTEGRATED:-}" = "1"
test "${GITHUB_REF:-refs/heads/sct/r5-integrated}" = "refs/heads/sct/r5-integrated" -o "${SCT_M84_INTEGRATED:-}" = "1"
umask 077
# shellcheck disable=SC1091
source tool/ci/r612_m84_disposable_stack_guard.sh
eval "$(supabase status -o env | grep -E '^(ANON_KEY|JWT_SECRET|API_URL|SERVICE_ROLE_KEY)=')"
test -n "${API_URL:-}" && test -n "${ANON_KEY:-}" && test -n "${JWT_SECRET:-}" && test -n "${SERVICE_ROLE_KEY:-}"
export SCT_M84_URL="${API_URL}/rest/v1"
export SCT_M84_AUTH_URL="${API_URL}"
export SCT_M84_ANON_KEY="${ANON_KEY}"
export SCT_M84_JWT_SECRET="${JWT_SECRET}"
export SCT_M84_SERVICE_ROLE_KEY="${SERVICE_ROLE_KEY}"
export SCT_M84_INTEGRATED_PASSWORD="${SCT_M84_INTEGRATED_PASSWORD:-r612-m84-disposable-pass}"
export SCT_M84_SYNTHETIC_SUB="11111111-1111-4111-8111-111111111111"
export SCT_M84_SYNTHETIC_SESSION="22222222-2222-4222-8222-222222222222"
export SCT_M84_GOTRUE_TOKEN_FILE="${RUNNER_TEMP:-/tmp}/sct-m84-gotrue.jwt"
PGPORT=54322
export PGPORT
r612_m84_resolve_db
r612_m84_assert_history_83
r612_m84_assert_full_stack
test "$(r612_m84_db_at "SELECT to_regnamespace('sct_session_private') IS NULL")" = t
run_file() { r612_m84_db_file "$1"; }
run_at() { r612_m84_db_at "$1"; }
docker exec "$SCT_M84_DB_CONTAINER" sh -c 'printf disposable > /tmp/sct-m84-disposable'
before_fp="$(docker exec -i "$SCT_M84_DB_CONTAINER" psql -U supabase_admin -d postgres -v ON_ERROR_STOP=1 -Atf - \
  < supabase/ci/r612_m84_catalog_fingerprint.sql | tr -d '\r\n')"
prev="$(run_at "SELECT coalesce((SELECT split_part(cfg, '=', 2) FROM pg_roles r, unnest(coalesce(r.rolconfig, ARRAY[]::text[])) cfg WHERE r.rolname='authenticator' AND cfg LIKE 'pgrst.db_pre_request=%' LIMIT 1), '')")"
docker exec "$SCT_M84_DB_CONTAINER" sh -c "printf '%s' '$prev' > /tmp/m84-pre-request.txt"
cleanup() {
  local original=$? final_fp
  trap - EXIT
  r612_m84_rollback_if_active
  final_fp="$(docker exec -i "$SCT_M84_DB_CONTAINER" psql -U supabase_admin -d postgres -v ON_ERROR_STOP=1 -Atf - \
    < supabase/ci/r612_m84_catalog_fingerprint.sql | tr -d '\r\n')"
  docker exec "$SCT_M84_DB_CONTAINER" rm -f /tmp/sct-m84-disposable /tmp/m84-pre-request.txt
  rm -f "$SCT_M84_GOTRUE_TOKEN_FILE" "$SCT_M84_GOTRUE_TOKEN_FILE.synthetic"
  if test "$before_fp" != "$final_fp"; then
    echo "FAIL: M84 integrated rollback fingerprint mismatch" >&2
    exit 1
  fi
  echo "PASS: M84 integrated rollback fingerprint exact (including source RLS and publication)"
  exit "$original"
}
trap cleanup EXIT
run_file supabase/ci/r612_m84_session_gate.sql
run_file supabase/ci/r612_m84_assert_gate_active.sql
python3 tool/ci/r612_m84_auth_seed.py
run_file supabase/ci/r612_m84_integrated_fixture.sql
docker exec -i "$SCT_M84_DB_CONTAINER" psql -U supabase_admin -d postgres -v ON_ERROR_STOP=1 <<SQL
INSERT INTO auth.sessions (id, user_id, created_at, updated_at)
VALUES (
  '22222222-2222-4222-8222-222222222222',
  '11111111-1111-4111-8111-111111111111',
  now(), now()
) ON CONFLICT (id) DO UPDATE SET user_id = EXCLUDED.user_id, updated_at = now();
SQL
export SCT_M84_PHASE=synthetic
export SCT_M84_SUBPHASE=before
python3 tool/ci/r612_m84_http_proof.py
run_at "DELETE FROM auth.sessions WHERE id = '22222222-2222-4222-8222-222222222222';"
export SCT_M84_SUBPHASE=after
python3 tool/ci/r612_m84_http_proof.py
export SCT_M84_PHASE=gotrue
export SCT_M84_TEST_EMAIL=m84-gotrue@example.com
export SCT_M84_TEST_PASSWORD="$SCT_M84_INTEGRATED_PASSWORD"
export SCT_M84_SUBPHASE=before
python3 tool/ci/r612_m84_http_proof.py
export SCT_M84_SUBPHASE=after
python3 tool/ci/r612_m84_http_proof.py
run_file supabase/ci/r612_m84_assert_gate_active.sql
export SCT_M84_DB_CONTAINER
python3 tool/ci/r612_m84_storage_api_proof.py
run_file supabase/ci/r612_m84_assert_gate_active.sql
python3 tool/ci/r612_m84_realtime_local_proof.py
run_file supabase/ci/r612_m84_session_gate_rollback.sql
after_fp="$(docker exec -i "$SCT_M84_DB_CONTAINER" psql -U supabase_admin -d postgres -v ON_ERROR_STOP=1 -Atf - \
  < supabase/ci/r612_m84_catalog_fingerprint.sql | tr -d '\r\n')"
test "$before_fp" = "$after_fp"
echo "PASS: M84 integrated Kong/Auth/Storage/Realtime proof"
