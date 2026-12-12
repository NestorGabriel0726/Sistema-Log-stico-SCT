#!/usr/bin/env bash
# Generate and prove M82 using the pinned CLI, only on the isolated CI stack.
# No persistent migration is added until the generated version/digest passes.
set -euo pipefail
umask 077
test "$GITHUB_ACTIONS" = true
test "$GITHUB_REF" = refs/heads/sct/r5-integrated
. "$(cd "$(dirname "$0")" && pwd -P)/sct_authorized_github_ref.sh"
cd "$(git rev-parse --show-toplevel)"
test "$(git rev-parse HEAD)" = "$GITHUB_SHA"
export PGHOST=127.0.0.1 PGPORT=54322 PGDATABASE=postgres PGUSER=postgres PGPASSWORD=postgres
unset PGSERVICE PGSERVICEFILE PGHOSTADDR SCT_LOCAL_PG_ADMIN_DSN SUPABASE_ACCESS_TOKEN
source_sql=supabase/ci/r54_m82_identity_release.sql
work="$(mktemp -d "$RUNNER_TEMP/r54-m82.XXXXXX")"
generated=""
phase=baseline
psql_local() { psql -XAtqw -v ON_ERROR_STOP=1 "$@"; }
history() {
  psql_local -c "SELECT string_agg(version,',' ORDER BY version) FROM supabase_migrations.schema_migrations"
}
catalog() {
  local excluded="$1"
  psql_local -c "SELECT encode(sha256(convert_to(jsonb_build_array(
    (SELECT jsonb_agg(jsonb_build_array(schemaname,tablename,policyname,permissive,roles,cmd,qual,with_check) ORDER BY schemaname,tablename,policyname)
      FROM pg_policies WHERE schemaname IN ('public','sct_financial_snapshot_private','storage')
      AND NOT ($excluded AND schemaname='public' AND (tablename,policyname) IN (
        ('passages','Authorized staff can view passages'),
        ('event_passengers','Event staff can view event passengers'),
        ('passage_passengers','Authorized staff can view passage passengers'),
        ('passenger_days','Event staff can view passenger days')))),
    (SELECT jsonb_agg(jsonb_build_array(n.nspname,c.relname,c.relrowsecurity,c.relforcerowsecurity,c.relacl::text,pg_get_userbyid(c.relowner)) ORDER BY n.nspname,c.relname)
      FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
      WHERE n.nspname IN ('public','sct_financial_snapshot_private','storage') AND c.relkind IN ('r','p','v','m')),
    (SELECT jsonb_agg(jsonb_build_array(p.oid::regprocedure::text,pg_get_functiondef(p.oid),p.proacl::text,pg_get_userbyid(p.proowner)) ORDER BY p.oid::regprocedure::text)
      FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
      WHERE n.nspname='sct_financial_snapshot_private' AND p.prokind='f'),
    (SELECT jsonb_build_array(rolname,rolsuper,rolinherit,rolcreaterole,rolcreatedb,rolcanlogin,rolreplication,rolbypassrls)
      FROM pg_roles WHERE rolname='sct_financial_snapshot_executor'),
    (SELECT jsonb_agg(jsonb_build_array(pg_get_userbyid(roleid),pg_get_userbyid(member),admin_option,inherit_option,set_option) ORDER BY pg_get_userbyid(roleid),pg_get_userbyid(member))
      FROM pg_auth_members WHERE pg_get_userbyid(roleid)='sct_financial_snapshot_executor' OR pg_get_userbyid(member)='sct_financial_snapshot_executor')
  )::text,'UTF8')),'hex')"
}
verify_historical_files() {
  test "$(git ls-files 'supabase/migrations/*.sql' | wc -l)" -eq 81
  git diff --exit-code HEAD -- supabase/migrations >/dev/null
}
verify_historical_files
bash tool/ci/r54_m81_release_identity.sh installed
baseline_history="$(history)"
baseline="$(catalog false)"
unchanged="$(catalog true)"
cleanup() {
  local rc=$?
  trap - EXIT
  if ((rc!=0)); then
    printf 'R54_M82_FAILURE phase=%s exit=%s\n' "$phase" "$rc"
    for log in "$work"/*.log; do
      [[ -f "$log" ]] || continue
      grep -Eo 'R54_[A-Z0-9_]+|SQLSTATE [0-9A-Z]{5}|(ERROR|FATAL): +[0-9A-Z]{5}:' "$log" | sort -u || true
    done
  fi
  if [[ -n "$generated" ]]; then
    rm -f -- "$generated"
    supabase db reset --local --no-seed > "$work/restore.log" 2>&1
    bash tool/ci/r54_m81_release_identity.sh installed
    test "$(history)" = "$baseline_history"
    test "$(catalog false)" = "$baseline"
    echo 'PASS: R54 M82 disposable proof restored exact M81 catalog and history'
  fi
  verify_historical_files
  rm -rf -- "$work"
  exit "$rc"
}
trap cleanup EXIT
phase=source
# Exact SQL already exercised by the approved SDK B-A-B proof.
python3 - "$source_sql" <<'PY'
from pathlib import Path
import sys
dart=Path("tool/ci/realtime_private_r21_live_test.dart").read_text()
start=dart.index('  final sql=r"""\nBEGIN;',dart.index("Future<void> _setR54IdentityCandidate"))
end=dart.index('""".replaceAll(\'__SCT_MODE__\',mode);',start)
body=dart[start+len('  final sql=r"""\n'):end].replace("__SCT_MODE__","install")
assert Path(sys.argv[1]).read_bytes()==body.encode()
assert body.startswith("BEGIN;\n") and body.endswith("COMMIT;\n")
assert body.splitlines().count("BEGIN;")==1 and body.splitlines().count("COMMIT;")==1
PY
phase=advisors_before
supabase migration new --help > "$work/new.help" 2>&1
supabase migration up --help > "$work/up.help" 2>&1
supabase db advisors --help > "$work/advisors.help" 2>&1
supabase db advisors --local --type security --level warn --fail-on none --output-format json > "$work/before.json" 2>"$work/before.err"
phase=generate
supabase migration new r54_financial_identity_sets > "$work/new.log" 2>&1
mapfile -t candidates < <(find supabase/migrations -maxdepth 1 -type f -name '*_r54_financial_identity_sets.sql' | sort)
test "${#candidates[@]}" = 1
generated="${candidates[0]}"
[[ "$generated" =~ ^supabase/migrations/([0-9]{14})_r54_financial_identity_sets\.sql$ ]]
version="${BASH_REMATCH[1]}"
[[ "$version" > 20261212151320 ]]
test "$(find supabase/migrations -maxdepth 1 -name '*.sql' | wc -l)" -eq 82
cp "$source_sql" "$generated"
digest="$(sha256sum "$generated" | cut -d' ' -f1)"
printf 'R54_M82_GENERATED version=%s sha256=%s path=%s\n' "$version" "$digest" "$generated"
phase=rollback
python3 - "$generated" <<'PY'
from pathlib import Path
import sys
p=Path(sys.argv[1])
data=p.read_bytes()
commit=b"COMMIT;\n"
assert data.endswith(commit)
p.write_bytes(data[:-len(commit)]+b"DO $fault$ BEGIN RAISE EXCEPTION USING ERRCODE='P0001',MESSAGE='R54_M82_FORCED_ROLLBACK'; END $fault$;\n"+commit)
PY
if supabase migration up --local > "$work/fault.log" 2>&1; then exit 1; fi
grep -Fq 'R54_M82_FORCED_ROLLBACK' "$work/fault.log"
grep -Fq 'SQLSTATE P0001' "$work/fault.log"
test "$(history)" = "$baseline_history"
test "$(catalog false)" = "$baseline"
echo 'PASS: R54 M82 CLI P0001 rollback exact M81 catalog and history'
cp "$source_sql" "$generated"
verify_installed() {
  test "$(history)" = "$baseline_history,$version"
  test "$(catalog true)" = "$unchanged"
  test "$(catalog false)" != "$baseline"
  cmp -s "$source_sql" "$generated"
  printf '%s  %s\n' "$digest" "$generated" | sha256sum -c - >/dev/null
  test "$(psql_local -c "SELECT count(*) FROM pg_policies WHERE schemaname='public' AND (tablename,policyname) IN (('passages','Authorized staff can view passages'),('event_passengers','Event staff can view event passengers'),('passage_passengers','Authorized staff can view passage passengers'),('passenger_days','Event staff can view passenger days')) AND cmd='SELECT' AND qual LIKE '%sct_financial_snapshot_executor%'")" = 4
  test "$(psql_local -c "SELECT (NOT push_enqueue_enabled AND NOT device_register_enabled)::int FROM sct_push_private.beta_policy WHERE singleton")" = 1
  verify_historical_files
}
phase=incremental
supabase migration up --local > "$work/install.log" 2>&1
verify_installed
incremental="$(catalog false)"
printf 'PASS: R54 M82 incremental exact four-policy catalog sha256=%s\n' "$incremental"
phase=advisors_after
supabase db advisors --local --type security --level warn --fail-on none --output-format json > "$work/after.json" 2>"$work/after.err"
python3 tool/ci/r42_security_advisor_delta.py "$work/before.json" "$work/after.json"
phase=reset
supabase db reset --local --no-seed > "$work/reset.log" 2>&1
verify_installed
test "$(catalog false)" = "$incremental"
echo "PASS: R54 M82 clean reset exact incremental catalog sha256=$incremental"
printf 'PASS: R54 M82 generated release version=%s sha256=%s historical_files=81\n' "$version" "$digest"
phase=complete
