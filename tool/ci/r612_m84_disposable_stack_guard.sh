#!/usr/bin/env bash
# Positive identification of an authorized disposable Supabase DB container.
set -euo pipefail

r612_m84_resolve_db() {
  local port="${PGPORT:-54322}"
  test "${PGHOST:-127.0.0.1}" = "127.0.0.1"
  local names count
  names="$(docker ps --filter "publish=${port}" --format '{{.Names}}')"
  count="$(printf '%s\n' "$names" | sed '/^$/d' | wc -l | tr -d ' ')"
  test "$count" = "1"
  SCT_M84_DB_CONTAINER="$(printf '%s\n' "$names" | head -n 1)"
  case "$SCT_M84_DB_CONTAINER" in
    supabase_db_sct-r651-repro|supabase_db_sct-r652-pgtap|supabase_db_restore-target)
      ;;
    *)
      echo "REFUSING_UNRECOGNIZED_DISPOSABLE_DB:${SCT_M84_DB_CONTAINER}" >&2
      return 2
      ;;
  esac
  if test "${SCT_M84_ALLOW_RESTORE_TARGET:-}" != "1" \
    && test "$SCT_M84_DB_CONTAINER" = "supabase_db_restore-target"; then
    case "${GITHUB_REF:-}" in
      refs/heads/sct/r5-integrated) ;;
      *)
        echo "REFUSING_PROTECTED_RESTORE_TARGET" >&2
        return 2
        ;;
    esac
  fi
  export SCT_M84_DB_CONTAINER
}

r612_m84_db_at() {
  docker exec "$SCT_M84_DB_CONTAINER" psql -U supabase_admin -d postgres -v ON_ERROR_STOP=1 -Atc "$1"
}

r612_m84_db_file() {
  docker exec -i "$SCT_M84_DB_CONTAINER" psql -U supabase_admin -d postgres -v ON_ERROR_STOP=1 -f - < "$1"
}

r612_m84_assert_history_83() {
  test "$(r612_m84_db_at "SELECT count(*)::text || '|' || max(version) FROM supabase_migrations.schema_migrations")" \
    = "83|20261213005021"
}

r612_m84_assert_full_stack() {
  test -n "${API_URL:-}"
  local host
  host="$(printf '%s' "$API_URL" | sed -E 's#^https?://([^/:]+).*#\1#')"
  test "$host" = "127.0.0.1" -o "$host" = "localhost"
  docker ps --format '{{.Names}}' | grep -q 'supabase_kong_'
  docker ps --format '{{.Names}}' | grep -q 'supabase_auth_'
  docker ps --format '{{.Names}}' | grep -q 'supabase_storage_'
  docker ps --format '{{.Names}}' | grep -q 'realtime'
}

r612_m84_assert_m84_active() {
  test "$(r612_m84_db_at "SELECT EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'sct_reject_revoked_session')")" = t
  test "$(r612_m84_db_at "SELECT count(*) FROM pg_roles r, unnest(coalesce(r.rolconfig, ARRAY[]::text[])) cfg WHERE r.rolname='authenticator' AND cfg = 'pgrst.db_pre_request=public.sct_reject_revoked_session'")" = "1"
}

r612_m84_rollback_if_active() {
  if test "$(r612_m84_db_at "SELECT EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'sct_reject_revoked_session')")" = t; then
    r612_m84_db_file supabase/ci/r612_m84_session_gate_rollback.sql
  fi
}