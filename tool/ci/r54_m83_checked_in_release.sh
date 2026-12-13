#!/usr/bin/env bash
# Validate the exact generated M83 bytes on disposable CI after M82.
set -euo pipefail
umask 077
test "$GITHUB_ACTIONS" = true
test "$GITHUB_REF" = refs/heads/sct/r5-integrated
. "$(cd "$(dirname "$0")" && pwd -P)/sct_authorized_github_ref.sh"
cd "$(git rev-parse --show-toplevel)"
test "$(git rev-parse HEAD)" = "$GITHUB_SHA"
export PGHOST=127.0.0.1 PGPORT=54322 PGDATABASE=postgres PGUSER=postgres PGPASSWORD=postgres
unset PGSERVICE PGSERVICEFILE PGHOSTADDR SCT_LOCAL_PG_ADMIN_DSN SUPABASE_ACCESS_TOKEN
source_sql=supabase/ci/r54_m83_legacy_summary_release.sql
work="$(mktemp -d "$RUNNER_TEMP/r54-m83.XXXXXX")"
generated=""
phase=baseline
psql_local() { psql -XAtqw -v ON_ERROR_STOP=1 "$@"; }
history() { psql_local -c "SELECT string_agg(version,',' ORDER BY version) FROM supabase_migrations.schema_migrations"; }
verify_files() {
  local oid path count=0
  while read -r oid path; do
    test "$(git hash-object "$path")" = "$oid"
    count=$((count+1))
  done < supabase/ci/r54_m82_git_blobs.txt
  test "$count" -eq 82
  test "$(git ls-files 'supabase/migrations/*.sql' | wc -l)" -eq 83
  bash tool/ci/r54_m83_release_identity.sh history
}
catalog() {
  psql_local -c "SELECT encode(sha256(convert_to(jsonb_build_array(
    (SELECT jsonb_agg(to_jsonb(p) ORDER BY schemaname,tablename,policyname)
       FROM pg_policies p WHERE schemaname IN ('public','storage','sct_financial_snapshot_private','sct_receipt_gc_private')),
    (SELECT jsonb_agg(jsonb_build_array(n.nspname,c.relname,c.relkind,c.reloptions,c.relacl::text,
       pg_get_userbyid(c.relowner),c.relrowsecurity,c.relforcerowsecurity,
       (SELECT jsonb_agg(jsonb_build_array(a.attname,format_type(a.atttypid,a.atttypmod),a.attacl::text,a.attnotnull)
         ORDER BY a.attnum) FROM pg_attribute a WHERE a.attrelid=c.oid AND a.attnum>0 AND NOT a.attisdropped))
       ORDER BY n.nspname,c.relname)
       FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
       WHERE n.nspname IN ('public','storage','sct_financial_snapshot_private','sct_receipt_gc_private') AND c.relkind IN ('r','p','v','m')),
    (SELECT jsonb_agg(jsonb_build_array(n.nspname,c.relname,pg_get_viewdef(c.oid,false)) ORDER BY n.nspname,c.relname)
       FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
       WHERE n.nspname IN ('public','storage','sct_financial_snapshot_private','sct_receipt_gc_private')
         AND c.relkind IN ('v','m') AND NOT (n.nspname='public' AND c.relname='passage_financial_summary')),
    (SELECT jsonb_agg(jsonb_build_array(p.oid::regprocedure::text,pg_get_functiondef(p.oid),p.proacl::text,pg_get_userbyid(p.proowner)) ORDER BY p.oid::regprocedure::text)
       FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
       WHERE n.nspname IN ('public','sct_financial_snapshot_private','sct_receipt_gc_private') AND p.prokind='f')
  )::text,'UTF8')),'hex')"
}
view_digest() { psql_local -c "SELECT encode(sha256(convert_to(pg_get_viewdef('public.passage_financial_summary'::regclass,false),'UTF8')),'hex')"; }
verify_files
bash tool/ci/r54_m82_release_identity.sh installed
baseline_history="$(history)"
baseline_catalog="$(catalog)"
baseline_view="$(view_digest)"
cleanup() {
  local rc=$?
  trap - EXIT
  if ((rc!=0)); then
    printf 'R54_M83_FAILURE phase=%s exit=%s\n' "$phase" "$rc"
    for log in "$work"/*.log; do
      [[ -f "$log" ]] || continue
      grep -Eo 'R54_[A-Z0-9_]+|SQLSTATE [0-9A-Z]{5}|(ERROR|FATAL): +[0-9A-Z]{5}:' "$log" | sort -u || true
    done
  fi
  if [[ -n "$generated" ]]; then
    cp "$source_sql" "$generated"
    bash tool/ci/r54_m83_release_identity.sh park
    supabase db reset --local --no-seed > "$work/restore.log" 2>&1
    bash tool/ci/r54_m82_release_identity.sh installed
    test "$(history)" = "$baseline_history"
    test "$(catalog)" = "$baseline_catalog"
    test "$(view_digest)" = "$baseline_view"
    echo 'PASS: R54 M83 checked-in proof restored exact M82 view catalog and history'
    bash tool/ci/r54_m83_release_identity.sh restore
    if ((rc==0)); then
      supabase migration up --local > "$work/final-install.log" 2>&1
      verify_installed
      test "$(view_digest)" = "$incremental"
      echo 'PASS: R54 M83 exact checked-in release restored and installed after M82 proof'
    fi
  fi
  verify_files
  rm -rf -- "$work"
  exit "$rc"
}
trap cleanup EXIT
phase=source
python3 - "$source_sql" <<'PY'
from pathlib import Path
import sys
candidate=Path("tool/ci/r54_legacy_summary_candidate.sql").read_bytes()
assert Path(sys.argv[1]).read_bytes()==b"BEGIN;\n"+candidate+b"COMMIT;\n"
assert b"WITH (security_invoker = true)" in candidate
PY
phase=advisors_before
supabase migration new --help > "$work/new.help" 2>&1
supabase migration up --help > "$work/up.help" 2>&1
supabase db advisors --help > "$work/advisors.help" 2>&1
supabase db advisors --local --type security --level warn --fail-on none --output-format json > "$work/before.json" 2>"$work/before.err"
phase=checked_in
bash tool/ci/r54_m83_release_identity.sh restore
generated="supabase/migrations/20261213005021_r54_legacy_summary_lateral.sql"
version="20261213005021"
digest="7a335834a3e34a7a74795d8b985c8093440d40f4cad393dc96d83c91588b5256"
cmp -s "$source_sql" "$generated"
printf '%s  %s\n' "$digest" "$generated" | sha256sum -c - >/dev/null
printf 'R54_M83_CHECKED_IN version=%s sha256=%s path=%s\n' "$version" "$digest" "$generated"
phase=rollback
python3 - "$generated" <<'PY'
from pathlib import Path
import sys
p=Path(sys.argv[1])
data=p.read_bytes()
commit=b"COMMIT;\n"
assert data.endswith(commit)
p.write_bytes(data[:-len(commit)]+b"DO $fault$ BEGIN RAISE EXCEPTION USING ERRCODE='P0001',MESSAGE='R54_M83_FORCED_ROLLBACK'; END $fault$;\n"+commit)
PY
if supabase migration up --local > "$work/fault.log" 2>&1; then exit 1; fi
grep -Fq 'R54_M83_FORCED_ROLLBACK' "$work/fault.log"
grep -Fq 'SQLSTATE P0001' "$work/fault.log"
test "$(history)" = "$baseline_history"
test "$(catalog)" = "$baseline_catalog"
test "$(view_digest)" = "$baseline_view"
echo 'PASS: R54 M83 CLI P0001 rollback exact M82 view catalog and history'
cp "$source_sql" "$generated"
verify_installed() {
  test "$(history)" = "$baseline_history,$version"
  test "$(catalog)" = "$baseline_catalog"
  test "$(view_digest)" != "$baseline_view"
  cmp -s "$source_sql" "$generated"
  printf '%s  %s\n' "$digest" "$generated" | sha256sum -c - >/dev/null
  test "$(psql_local -c "SELECT count(*) FROM pg_class WHERE oid='public.passage_financial_summary'::regclass AND reloptions @> ARRAY['security_invoker=true'] AND pg_get_viewdef(oid,false) LIKE '%LATERAL%'")" = 1
  test "$(psql_local -c "SELECT (NOT push_enqueue_enabled AND NOT device_register_enabled)::int FROM sct_push_private.beta_policy WHERE singleton")" = 1
  verify_files
  bash tool/ci/r54_m83_release_identity.sh installed
}
phase=incremental
supabase migration up --local > "$work/install.log" 2>&1
verify_installed
incremental="$(view_digest)"
printf 'PASS: R54 M83 incremental exact view sha256=%s unchanged catalog\n' "$incremental"
phase=advisors_after
supabase db advisors --local --type security --level warn --fail-on none --output-format json > "$work/after.json" 2>"$work/after.err"
python3 tool/ci/r42_security_advisor_delta.py "$work/before.json" "$work/after.json"
phase=reset
supabase db reset --local --no-seed > "$work/reset.log" 2>&1
verify_installed
test "$(view_digest)" = "$incremental"
printf 'PASS: R54 M83 clean reset exact incremental view sha256=%s\n' "$incremental"
printf 'PASS: R54 M83 checked-in release version=%s sha256=%s historical_files=82\n' "$version" "$digest"
phase=complete
