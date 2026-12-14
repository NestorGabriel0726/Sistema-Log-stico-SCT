#!/usr/bin/env bash
# Apply, assert and roll back the M84 candidate on the local disposable stack.
# Refuses São Paulo and the protected local databases.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
port="${PGPORT:-54322}"
case "$port" in
  54322|54342) ;;
  *) echo "REFUSING_UNEXPECTED_PORT" >&2; exit 2 ;;
esac
if test "${PGHOST:-127.0.0.1}" != "127.0.0.1"; then
  echo "REFUSING_NONLOCAL_HOST" >&2
  exit 2
fi
names="$(docker ps --filter "publish=${port}" --format '{{.Names}}')"
count="$(printf '%s\n' "$names" | sed '/^$/d' | wc -l | tr -d ' ')"
test "$count" = "1"
name="$(printf '%s\n' "$names" | head -n 1)"
case "$name" in
  supabase_db_restore-target|supabase_db_sct-r64-rehearsal|supabase_db_sct-r652-restore|supabase_db_sct-r652-pgtap)
    echo "REFUSING_PROTECTED_STACK" >&2
    exit 2
    ;;
  supabase_db_*) ;;
  *) echo "REFUSING_UNEXPECTED_CONTAINER" >&2; exit 2 ;;
esac
docker exec "$name" sh -c 'printf disposable > /tmp/sct-m84-disposable'
cleanup() {
  docker exec "$name" rm -f /tmp/sct-m84-disposable || true
}
trap cleanup EXIT
run_at() {
  docker exec "$name" psql -U supabase_admin -d postgres -v ON_ERROR_STOP=1 -Atc "$1"
}
run_file() {
  docker exec -i "$name" psql -U supabase_admin -d postgres -v ON_ERROR_STOP=1 -f - < "$1"
}
history="$(run_at "SELECT count(*)::text || '|' || max(version) FROM supabase_migrations.schema_migrations")"
test "$history" = "83|20261213005021"
prev="$(run_at "SELECT coalesce((SELECT split_part(cfg, '=', 2) FROM pg_roles r, unnest(coalesce(r.rolconfig, ARRAY[]::text[])) cfg WHERE r.rolname='authenticator' AND cfg LIKE 'pgrst.db_pre_request=%' LIMIT 1), '')")"
docker exec "$name" sh -c "printf '%s' '$prev' > /tmp/m84-pre-request.txt"
run_file supabase/ci/r612_m84_session_gate.sql
run_file supabase/ci/r612_m84_session_gate_test.sql
run_file supabase/ci/r612_m84_session_gate_rollback.sql
left="$(run_at "SELECT count(*) FROM pg_roles r, unnest(coalesce(r.rolconfig, ARRAY[]::text[])) cfg WHERE r.rolname='authenticator' AND cfg LIKE 'pgrst.db_pre_request=%'")"
if test -n "$prev"; then
  test "$left" = "1"
else
  test "$left" = "0"
fi
history="$(run_at "SELECT count(*)::text || '|' || max(version) FROM supabase_migrations.schema_migrations")"
test "$history" = "83|20261213005021"
echo "PASS: M84 local proof applied, asserted and rolled back"
