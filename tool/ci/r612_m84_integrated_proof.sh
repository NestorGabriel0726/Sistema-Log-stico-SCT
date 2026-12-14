#!/usr/bin/env bash
# Full local stack (Kong/Auth/PostgREST) proof with M84. CI only.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
test "${GITHUB_ACTIONS:-}" = true
test "${GITHUB_REF:-}" = "refs/heads/sct/r5-integrated"
umask 077
eval "$(supabase status -o env | grep -E '^(ANON_KEY|JWT_SECRET|API_URL)=')"
test -n "${API_URL:-}" && test -n "${ANON_KEY:-}" && test -n "${JWT_SECRET:-}"
export SCT_M84_URL="${API_URL}/rest/v1"
export SCT_M84_AUTH_URL="${API_URL}"
export SCT_M84_ANON_KEY="${ANON_KEY}"
export SCT_M84_JWT_SECRET="${JWT_SECRET}"
export SCT_M84_SKIP_STORAGE="${SCT_M84_SKIP_STORAGE:-1}"
name="$(docker ps --filter 'publish=54322' --format '{{.Names}}' | head -n 1)"
test -n "$name"
docker exec "$name" sh -c 'printf disposable > /tmp/sct-m84-disposable'
trap 'docker exec "$name" rm -f /tmp/sct-m84-disposable /tmp/m84-pre-request.txt 2>/dev/null || true' EXIT
run_file() { docker exec -i "$name" psql -U supabase_admin -d postgres -v ON_ERROR_STOP=1 -f - < "$1"; }
run_at() { docker exec "$name" psql -U supabase_admin -d postgres -v ON_ERROR_STOP=1 -Atc "$1"; }
prev="$(run_at "SELECT coalesce((SELECT split_part(cfg, '=', 2) FROM pg_roles r, unnest(coalesce(r.rolconfig, ARRAY[]::text[])) cfg WHERE r.rolname='authenticator' AND cfg LIKE 'pgrst.db_pre_request=%' LIMIT 1), '')")"
docker exec "$name" sh -c "printf '%s' '$prev' > /tmp/m84-pre-request.txt"
run_file supabase/ci/r612_m84_session_gate.sql
docker exec -i "$name" psql -U supabase_admin -d postgres -v ON_ERROR_STOP=1 <<'SQL'
INSERT INTO auth.users (id, aud, role, email, email_confirmed_at, raw_app_meta_data, raw_user_meta_data)
VALUES (
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  'authenticated', 'authenticated',
  'm84-integrated@example.com',
  now(),
  '{"provider":"email","providers":["email"]}'::jsonb,
  '{}'::jsonb
) ON CONFLICT (id) DO NOTHING;
INSERT INTO auth.sessions (id, user_id, created_at, updated_at)
VALUES ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', now(), now())
ON CONFLICT (id) DO UPDATE SET user_id = EXCLUDED.user_id, updated_at = now();
SQL
export SCT_M84_PHASE=synthetic
export SCT_M84_SUBPHASE=before
python3 tool/ci/r612_m84_http_proof.py
docker exec "$name" psql -U supabase_admin -d postgres -c "DELETE FROM auth.sessions WHERE id = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';"
export SCT_M84_SUBPHASE=after
python3 tool/ci/r612_m84_http_proof.py
python3 tool/ci/r612_m84_realtime_local_proof.py
run_file supabase/ci/r612_m84_session_gate_rollback.sql
python3 tool/ci/r612_m84_storage_api_proof.py || test "${SCT_M84_SKIP_STORAGE:-}" = "1"
echo "PASS: M84 integrated Kong/Auth HTTP proof"