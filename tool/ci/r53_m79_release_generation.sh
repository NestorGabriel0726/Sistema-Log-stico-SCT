#!/usr/bin/env bash
# Generate the release filename with the pinned CLI, then verify the exact
# reviewed candidate in a disposable M78 stack. No linked/hosted operations.
set -euo pipefail
umask 077
test "$GITHUB_ACTIONS" = true
test "$GITHUB_REF" = refs/heads/sct/r5-integrated
. "$(cd "$(dirname "$0")" && pwd -P)/sct_authorized_github_ref.sh"
cd "$(git rev-parse --show-toplevel)"
export PGHOST=127.0.0.1 PGPORT=54322 PGDATABASE=postgres PGUSER=postgres PGPASSWORD=postgres
unset PGSERVICE PGSERVICEFILE PGHOSTADDR SCT_LOCAL_PG_ADMIN_DSN SUPABASE_ACCESS_TOKEN
source_sql=supabase/ci/r53_contextual_colo_seat_occupancy_candidate.sql
psql_local() { psql -XAtqw -v ON_ERROR_STOP=1 "$@"; }
count_migrations() { psql_local -c 'SELECT count(*) FROM supabase_migrations.schema_migrations'; }
verify_m78() {
  test "$(count_migrations)" = 78 || return 1
  test "$(psql_local -c "SELECT (to_regprocedure('public.passenger_occupies_seat(public.passenger_category,date,date,integer)') IS NULL AND to_regprocedure('public.trg_r53_validate_colo_context()') IS NULL)::int")" = 1 || return 1
  test "$(psql_local -c "SELECT (NOT push_enqueue_enabled AND NOT device_register_enabled)::int FROM sct_push_private.beta_policy WHERE singleton")" = 1 || return 1
  test "$(psql_local -c "SELECT count(*) FROM public.congregations WHERE id::text ~ '^e13[5-9]0000-'")" = 0 || return 1
}
verify_history() {
  python3 - "$1" <<'PY'
import hashlib, pathlib, sys
expected={}
for line in pathlib.Path('supabase/ci/r53_m78_git_blobs.txt').read_text().splitlines():
    oid,path=line.split()
    expected[path]=oid
assert len(expected)==78
actual={p.as_posix() for p in pathlib.Path('supabase/migrations').glob('*.sql')}
extra=sys.argv[1]
assert actual==set(expected)|({extra} if extra else set())
for path,oid in expected.items():
    data=pathlib.Path(path).read_bytes()
    assert hashlib.sha1(b'blob '+str(len(data)).encode()+b'\0'+data).hexdigest()==oid
PY
}
generated=""
phase=baseline
restore() {
  local rc=$?
  trap - EXIT
  if ((rc != 0)); then
    printf "R53_C6_FAILURE phase=%s exit=%s\n" "$phase" "$rc"
    for log in "$RUNNER_TEMP"/r53_c6_{incremental,reset,fault}.log; do
      if [[ -f "$log" ]]; then
        grep -Eo "R53_[A-Z0-9_]+|SQLSTATE [0-9A-Z]{5}|(ERROR|FATAL): +[0-9A-Z]{5}:|unknown flag: --local" "$log" | sort -u || true
      fi
    done
  fi
  if [[ -n "$generated" ]]; then rm -f -- "$generated"; fi
  # Even if CLI generation fails after creating the file, remove only the
  # uniquely named untracked candidate (never any tracked migration).
  for p in supabase/migrations/*_r53_contextual_colo_seat_occupancy.sql; do
    [[ -e "$p" ]] || continue
    if git ls-files --error-unmatch "$p" >/dev/null 2>&1; then exit 1; fi
    rm -f -- "$p"
  done
  if verify_history "" && supabase db reset --local --no-seed > "$RUNNER_TEMP/r53_c6_restore.log" 2>&1 && verify_m78; then
    echo 'PASS: R53 C6 disposable generation restored exact M78'
  else
    echo '::error::R53 C6 restoration failed'
    exit 1
  fi
  exit "$rc"
}
verify_history ""
verify_m78
trap restore EXIT
phase=cli_help
supabase --version
supabase migration new --help > "$RUNNER_TEMP/r53_c6_new.help" 2>&1
supabase migration up --help > "$RUNNER_TEMP/r53_c6_up.help" 2>&1
# CLI v3.2.0 retains --local as a deprecated compatibility flag;
# it need not appear in help (same contract as R4.4B2 preflight).
phase=local_context
test "$(psql_local -c "SELECT (current_user='postgres' AND current_database()='postgres')::int")" = 1
mapfile -t dbs < <(docker ps --format '{{.Names}}' | grep '^supabase_db_')
test "${#dbs[@]}" = 1
echo 'PASS: R53 C6 pinned CLI help and local database context verified'
phase=cli_generate
supabase migration new r53_contextual_colo_seat_occupancy
shopt -s nullglob
files=(supabase/migrations/*_r53_contextual_colo_seat_occupancy.sql)
test "${#files[@]}" = 1
generated="${files[0]}"
[[ "$generated" =~ ^supabase/migrations/([0-9]{14})_r53_contextual_colo_seat_occupancy\.sql$ ]]
version="${BASH_REMATCH[1]}"
[[ "$version" > 20261211023000 ]]
test ! -s "$generated"
cp -- "$source_sql" "$generated"
cmp -s "$source_sql" "$generated"
verify_history "$generated"
sha="$(sha256sum "$generated" | cut -d' ' -f1)"
echo "R53_M79_GENERATED version=$version sha256=$sha path=$generated"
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
phase=incremental_install
supabase migration up --local > "$RUNNER_TEMP/r53_c6_incremental.log" 2>&1
phase=incremental_catalog
verify_m79
incremental="$(catalog_hash)"
[[ "$incremental" =~ ^[0-9a-f]{64}$ ]]
echo "PASS: R53 C6 incremental M78 to M79 version=$version catalog_sha256=$incremental"
phase=installed_concurrency
export SCT_R53_DISPOSABLE_CI=1
python3 supabase/tests/concurrency/r53_contextual_colo_concurrency_test.py | tee "$RUNNER_TEMP/r53_c6_concurrency.log"
test "$(grep -c '^PASS: R53 C5 ' "$RUNNER_TEMP/r53_c6_concurrency.log")" = 5
echo 'PASS: R53 C6 installed migration five concurrent RPC cases'
phase=clean_reset
supabase db reset --local --no-seed > "$RUNNER_TEMP/r53_c6_reset.log" 2>&1
phase=clean_catalog
verify_m79
test "$(catalog_hash)" = "$incremental"
test "$(psql_local -c "SELECT count(*) FROM public.congregations WHERE id::text ~ '^e13[5-9]0000-'")" = 0
verify_history "$generated"
cmp -s "$source_sql" "$generated"
echo "PASS: R53 C6 clean M79 reset exact incremental catalog version=$version sha256=$sha"
phase=complete
