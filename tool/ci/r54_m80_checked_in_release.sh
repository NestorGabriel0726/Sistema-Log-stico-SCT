#!/usr/bin/env bash
# Exact checked-in M80 proof; historical M79 starts with M80 parked.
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
config() { psql_local -c "SELECT proconfig::text FROM pg_proc WHERE oid='sct_financial_snapshot_private.open_snapshot(uuid,uuid,uuid)'::regprocedure"; }
catalog() {
  psql_local -c "SELECT encode(sha256(convert_to(jsonb_build_array(pg_get_functiondef(p.oid),p.proacl,p.prosecdef,p.proconfig,r.rolname,r.rolcanlogin,r.rolbypassrls,r.rolsuper)::text,'UTF8')),'hex') FROM pg_proc p JOIN pg_roles r ON r.oid=p.proowner WHERE p.oid='sct_financial_snapshot_private.open_snapshot(uuid,uuid,uuid)'::regprocedure"
}
verify_history() {
  python3 - "$1" <<'PY'
from pathlib import Path
import hashlib,sys
expected={}
for line in Path('supabase/ci/r53_m78_git_blobs.txt').read_text().splitlines():
    oid,path=line.split()
    assert path not in expected
    expected[path]=oid
assert len(expected)==78
version,digest=Path('supabase/ci/r53_m79_release_identity.txt').read_text().split()
m79=Path(f'supabase/migrations/{version}_r53_contextual_colo_seat_occupancy.sql')
assert hashlib.sha256(m79.read_bytes()).hexdigest()==digest
actual={p.as_posix() for p in Path('supabase/migrations').glob('*.sql')}
assert actual==set(expected)|{m79.as_posix()}|({sys.argv[1]} if sys.argv[1] else set())
for path,oid in expected.items():
    data=Path(path).read_bytes()
    assert hashlib.sha1(b'blob '+str(len(data)).encode()+b'\0'+data).hexdigest()==oid
PY
}
verify_history ""
test "$(count_migrations)" = 79
baseline="$(catalog)"
test -n "$baseline"
work="$(mktemp -d "$RUNNER_TEMP/r54-m80.XXXXXX")"
generated=""
release=tool/ci/r54_m80_release_identity.sh
parked="$RUNNER_TEMP/r54_m80_parked.sql"
test -f "$parked"
cp -- "$parked" "$work/original.sql"
phase=baseline
cleanup() {
  local rc=$?
  trap - EXIT
  if ((rc!=0)); then
    printf 'R54_M80_FAILURE phase=%s exit=%s\n' "$phase" "$rc"
    for log in "$work"/*.log; do
      [[ -f "$log" ]] || continue
      grep -Eo 'R54_[A-Z0-9_]+|SQLSTATE [0-9A-Z]{5}|(ERROR|FATAL): +[0-9A-Z]{5}:' "$log" | sort -u || true
    done
  fi
  # Always restore original bytes before any reset, including fault failures.
  if [[ -n "$generated" ]]; then
    cp -- "$work/original.sql" "$generated"
    bash "$release" park
  fi
  if verify_history "" && supabase db reset --local --no-seed > "$work/restore.log" 2>&1 && test "$(count_migrations)" = 79 && test "$(catalog)" = "$baseline"; then
    echo 'PASS: R54 M80 checked-in proof restored exact M79 capture catalog and history'
  else
    echo '::error::R54 M80 restoration failed'
    exit 1
  fi
  bash "$release" restore
  if ((rc==0)); then
    supabase migration up --local > "$work/final-install.log" 2>&1
    bash "$release" installed
    test "$(catalog)" = "$incremental"
    echo 'PASS: R54 M80 exact checked-in release restored and installed after M79 proof'
  fi
  rm -rf "$work"
  exit "$rc"
}
trap cleanup EXIT
phase=cli_help
supabase --version
supabase migration new --help > "$work/new.help" 2>&1
supabase migration up --help > "$work/up.help" 2>&1
supabase db advisors --help > "$work/advisors.help" 2>&1
test "$(psql_local -c "SELECT (current_user='postgres' AND current_database()='postgres')::int")" = 1
mapfile -t dbs < <(docker ps --format '{{.Names}}' | grep '^supabase_db_')
test "${#dbs[@]}" = 1
phase=advisor_baseline
supabase db advisors --local --type security --level warn --fail-on none --output-format json > "$work/before.json" 2>"$work/before.err"
phase=checked_in
bash "$release" restore
generated="$(bash "$release" path)"
read -r version digest < supabase/ci/r54_m80_release_identity.txt
verify_history "$generated"
cp "$work/original.sql" "$work/reviewed.sql"
cmp -s "$work/reviewed.sql" "$generated"
printf 'R54_M80_CHECKED_IN version=%s sha256=%s path=%s\n' "$version" "$digest" "$generated"
phase=rollback
cat >> "$generated" <<'SQL'
DO $r54_fault$ BEGIN RAISE EXCEPTION USING ERRCODE='P0001',MESSAGE='R54_M80_FORCED_ROLLBACK'; END $r54_fault$;
SQL
if supabase migration up --local > "$work/fault.log" 2>&1; then exit 1; fi
grep -Fq 'R54_M80_FORCED_ROLLBACK' "$work/fault.log"
grep -Fq 'SQLSTATE P0001' "$work/fault.log"
phase=rollback_history
actual_count="$(count_migrations)"
echo "R54_M80_ROLLBACK_HISTORY count=$actual_count expected=79"
test "$actual_count" = 79
phase=rollback_catalog
actual_catalog="$(catalog)"
echo "R54_M80_ROLLBACK_CATALOG actual=$actual_catalog expected=$baseline"
test "$actual_catalog" = "$baseline"
cp "$work/reviewed.sql" "$generated"
echo 'PASS: R54 M80 CLI forced rollback preserved M79 catalog and history'
phase=incremental
supabase migration up --local > "$work/install.log" 2>&1
verify_installed() {
  test "$(count_migrations)" = 80
  test "$(psql_local -c "SELECT count(*) FROM supabase_migrations.schema_migrations WHERE version='$version'")" = 1
  test "$(psql_local -c "SELECT (proconfig=ARRAY['search_path=\"\"','plan_cache_mode=force_generic_plan']::text[])::int FROM pg_proc WHERE oid='sct_financial_snapshot_private.open_snapshot(uuid,uuid,uuid)'::regprocedure")" = 1
  test "$(psql_local -c "SELECT (NOT push_enqueue_enabled AND NOT device_register_enabled)::int FROM sct_push_private.beta_policy WHERE singleton")" = 1
  verify_history "$generated"
  cmp -s "$work/reviewed.sql" "$generated"
}
verify_installed
bash "$release" installed
incremental="$(catalog)"
echo "PASS: R54 M80 incremental catalog sha256=$incremental"
phase=advisors
supabase db advisors --local --type security --level warn --fail-on none --output-format json > "$work/after.json" 2>"$work/after.err"
python3 tool/ci/r42_security_advisor_delta.py "$work/before.json" "$work/after.json"
phase=reset
supabase db reset --local --no-seed > "$work/reset.log" 2>&1
verify_installed
bash "$release" installed
test "$(catalog)" = "$incremental"
echo "PASS: R54 M80 clean reset exact incremental catalog version=$version sha256=$digest"
phase=complete
