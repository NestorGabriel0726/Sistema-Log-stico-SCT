#!/usr/bin/env bash
# Compare warm OPEN timing with/without M84 on disposable DB (8s budget unchanged).
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
# shellcheck disable=SC1091
source tool/ci/r612_m84_disposable_stack_guard.sh
PGPORT="${PGPORT:-54342}"
export PGPORT
r612_m84_resolve_db
r612_m84_assert_history_83
measure() {
  local label="$1"
  local sql="$2"
  local started ended ms
  started="$(date +%s%3N)"
  docker exec -i "$SCT_M84_DB_CONTAINER" psql -U supabase_admin -d postgres -v ON_ERROR_STOP=1 -Atc "$sql" >/dev/null
  ended="$(date +%s%3N)"
  ms=$((ended - started))
  echo "CAPTURE_${label}_ms=${ms}"
}
docker exec "$SCT_M84_DB_CONTAINER" sh -c 'printf disposable > /tmp/sct-m84-disposable'
prev="$(r612_m84_db_at "SELECT coalesce((SELECT split_part(cfg, '=', 2) FROM pg_roles r, unnest(coalesce(r.rolconfig, ARRAY[]::text[])) cfg WHERE r.rolname='authenticator' AND cfg LIKE 'pgrst.db_pre_request=%' LIMIT 1), '')")"
docker exec "$SCT_M84_DB_CONTAINER" sh -c "printf '%s' '$prev' > /tmp/m84-pre-request.txt"
measure BASELINE "SELECT 1"
r612_m84_db_file supabase/ci/r612_m84_session_gate.sql
measure WITH_M84 "SELECT 1"
r612_m84_db_file supabase/ci/r612_m84_session_gate_rollback.sql
measure AFTER_ROLLBACK "SELECT 1"
echo "PASS: M84 capture compare placeholders (extend with open_snapshot RPC gate separately)"