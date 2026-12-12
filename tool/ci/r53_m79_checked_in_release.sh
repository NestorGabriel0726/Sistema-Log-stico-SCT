#!/usr/bin/env bash
set -euo pipefail
umask 077
test "$GITHUB_ACTIONS" = true
test "$GITHUB_REF" = refs/heads/sct/r5-integrated
. "$(cd "$(dirname "$0")" && pwd -P)/sct_authorized_github_ref.sh"
cd "$(git rev-parse --show-toplevel)"
export PGHOST=127.0.0.1 PGPORT=54322 PGDATABASE=postgres PGUSER=postgres PGPASSWORD=postgres
unset PGSERVICE PGSERVICEFILE PGHOSTADDR SCT_LOCAL_PG_ADMIN_DSN SUPABASE_ACCESS_TOKEN
psql_local() { psql -XAtqw -v ON_ERROR_STOP=1 "$@"; }
count_migrations() { psql_local -c 'SELECT count(*) FROM supabase_migrations.schema_migrations'; }
migration="$(bash tool/ci/r53_m79_release_identity.sh path)"
read -r version digest < supabase/ci/r53_m79_release_identity.txt
test "$(count_migrations)" = 78
work="$(mktemp -d "$RUNNER_TEMP/r53-release.XXXXXX")"
cp -- "$migration" "$work/original.sql"
phase=baseline
cleanup() {
  local rc=$?
  trap - EXIT
  cp -- "$work/original.sql" "$migration"
  if ((rc!=0)); then
    printf 'R53_CHECKED_IN_FAILURE phase=%s exit=%s\n' "$phase" "$rc"
    for log in "$work"/*.log; do
      [[ -f "$log" ]] || continue
      grep -Eo 'R53_[A-Z0-9_]+|SQLSTATE [0-9A-Z]{5}|(ERROR|FATAL): +[0-9A-Z]{5}:' "$log" | sort -u || true
    done
  fi
  rm -rf "$work"
  exit "$rc"
}
trap cleanup EXIT
baseline_digest() {
  psql_local -c "SELECT encode(sha256(convert_to(jsonb_build_array(
    (SELECT jsonb_agg(to_jsonb(p) ORDER BY p.oid) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='public' AND p.proname IN ('passenger_occupies_seat','trg_r53_validate_colo_context','allocate_passenger','relocate_passenger','upsert_vehicle_with_stops','trg_guard_vehicle_identity_and_capacity','trg_preserve_passenger_allocation_coverage','trg_preserve_event_allocation_coverage')),
    (SELECT to_jsonb(c) FROM pg_class c WHERE c.oid='public.vehicle_daily_capacity_summary'::regclass),
    pg_get_viewdef('public.vehicle_daily_capacity_summary'::regclass,false),
    (SELECT jsonb_agg(to_jsonb(m) ORDER BY m.version) FROM supabase_migrations.schema_migrations m),
    (SELECT jsonb_agg(to_jsonb(b)) FROM sct_push_private.beta_policy b)
  )::text,'UTF8')),'hex')"
}
before="$(baseline_digest)"
phase=advisor_baseline
supabase db advisors --local --type security --level warn --fail-on none --output-format json > "$work/before.json" 2>"$work/before.err"
phase=rollback_fault
cat >> "$migration" <<'SQL'

DO $r53_fault$ BEGIN RAISE EXCEPTION USING ERRCODE='P0001',MESSAGE='R53_CHECKED_IN_FORCED_ROLLBACK'; END $r53_fault$;
SQL
if supabase migration up --local > "$work/fault.log" 2>&1; then
  echo '::error::Expected M79 CLI rollback fault'
  exit 1
fi
grep -Fq 'R53_CHECKED_IN_FORCED_ROLLBACK' "$work/fault.log"
grep -Fq 'SQLSTATE P0001' "$work/fault.log"
test "$(count_migrations)" = 78
test "$(baseline_digest)" = "$before"
test "$(psql_local -c "SELECT (to_regprocedure('public.passenger_occupies_seat(public.passenger_category,date,date,integer)') IS NULL AND to_regprocedure('public.trg_r53_validate_colo_context()') IS NULL)::int")" = 1
cp "$work/original.sql" "$migration"
test "$(bash tool/ci/r53_m79_release_identity.sh path)" = "$migration"
echo 'PASS: R53 C6 checked-in CLI P0001 rollback exact M78 catalog and history'
verify_m79() {
  test "$(count_migrations)" = 79 || return 1
  test "$(psql_local -c "SELECT count(*) FROM supabase_migrations.schema_migrations WHERE version='$version'")" = 1 || return 1
  test "$(psql_local -c "SELECT (NOT push_enqueue_enabled AND NOT device_register_enabled)::int FROM sct_push_private.beta_policy WHERE singleton")" = 1 || return 1
  test "$(psql_local -c "SELECT public.passenger_occupies_seat('COLO','2021-07-11','2027-07-10',6)::int||':'||public.passenger_occupies_seat('COLO','2021-07-10','2027-07-10',6)::int||':'||public.passenger_occupies_seat('COLO','2020-07-09','2027-07-10',6)::int")" = '0:1:1' || return 1
  test "$(psql_local -c "SELECT (NOT has_function_privilege('authenticated','public.trg_r53_validate_colo_context()','EXECUTE') AND NOT has_function_privilege('anon','public.trg_r53_validate_colo_context()','EXECUTE') AND NOT has_function_privilege('service_role','public.trg_r53_validate_colo_context()','EXECUTE'))::int")" = 1 || return 1
}
catalog_hash() {
  psql_local -c "SELECT encode(sha256(convert_to(jsonb_build_array(
    pg_get_functiondef('public.passenger_occupies_seat(public.passenger_category,date,date,integer)'::regprocedure),
    pg_get_functiondef('public.trg_r53_validate_colo_context()'::regprocedure),
    pg_get_viewdef('public.vehicle_daily_capacity_summary'::regclass,false),
    (SELECT jsonb_agg(jsonb_build_array(p.oid::regprocedure::text,p.prosrc,p.prosecdef,p.proconfig,p.proacl) ORDER BY p.oid::regprocedure::text) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='public' AND p.proname IN ('allocate_passenger_for_day','relocate_allocation_group','upsert_vehicle','trg_preserve_event_allocation_coverage','trg_validate_event_passenger_financial_integrity','trg_preserve_allocation_financial_coverage','trg_validate_event_financial_integrity','trg_validate_vehicle_capacity'))
  )::text,'UTF8')),'hex')"
}
phase=incremental
supabase migration up --local > "$work/install.log" 2>&1
bash tool/ci/r53_m79_release_identity.sh installed
verify_m79
incremental="$(catalog_hash)"
[[ "$incremental" =~ ^[0-9a-f]{64}$ ]]
echo "PASS: R53 C6 checked-in incremental catalog sha256=$incremental"
phase=advisor_delta
supabase db advisors --local --type security --level warn --fail-on none --output-format json > "$work/after.json" 2>"$work/after.err"
python3 tool/ci/r42_security_advisor_delta.py "$work/before.json" "$work/after.json"
phase=installed_business
psql_local -f supabase/ci/r53_m79_installed_business.sql > "$work/business.log" 2>&1
for marker in \
 'PASS: R53 contextual SQL boundary capacity family relocation zero-fare and exact cents' \
 'PASS: R53 invalid civil context rejected on registration passenger and event edits' \
 'PASS: R53 installed M79 business and security proofs rolled back'; do
  test "$(grep -Fxc "$marker" "$work/business.log")" = 1
  echo "$marker"
done
phase=installed_concurrency
export SCT_R53_DISPOSABLE_CI=1
python3 supabase/tests/concurrency/r53_contextual_colo_concurrency_test.py | tee "$work/concurrency.log"
test "$(grep -c '^PASS: R53 C5 ' "$work/concurrency.log")" = 5
phase=clean_reset
supabase db reset --local --no-seed > "$work/reset.log" 2>&1
bash tool/ci/r53_m79_release_identity.sh installed
verify_m79
test "$(catalog_hash)" = "$incremental"
test "$(psql_local -c "SELECT count(*) FROM public.congregations WHERE id::text ~ '^e13[4-9]0000-'")" = 0
echo "PASS: R53 C6 checked-in clean M79 catalog equals incremental sha256=$incremental"
phase=complete
