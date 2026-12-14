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
  # Fresh GitHub-hosted project stack, or explicit local reproduction only.
  if test "${GITHUB_ACTIONS:-}" = true; then
    test "${RUNNER_ENVIRONMENT:-}" = github-hosted
    test "${GITHUB_REF:-}" = refs/heads/sct/r5-integrated
    test "$port" = 54322
    local project
    project="$(sed -nE 's/^project_id = "([A-Za-z0-9_-]+)"$/\1/p' supabase/config.toml)"
    test -n "$project"
    case "$SCT_M84_DB_CONTAINER" in
      "supabase_db_$project"|"supabase_db_${project,,}") ;;
      *) echo REFUSING_UNEXPECTED_CI_PROJECT >&2; return 2 ;;
    esac
  else
    test "${SCT_M84_LOCAL_DISPOSABLE:-}" = 1
    test "$port" = 54342
    test "$SCT_M84_DB_CONTAINER" = supabase_db_sct-r651-repro
  fi
  test -z "${DOCKER_HOST:-}"
  test "$(docker inspect --format '{{.State.Running}}' "$SCT_M84_DB_CONTAINER")" = true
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
  local suffix="${SCT_M84_DB_CONTAINER#supabase_db_}" service
  for service in kong auth storage realtime rest; do
    test "$(docker inspect --format '{{.State.Running}}' "supabase_${service}_${suffix}")" = true
  done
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