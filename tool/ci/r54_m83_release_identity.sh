#!/usr/bin/env bash
set -euo pipefail
umask 077
test "$GITHUB_ACTIONS" = true
test "$GITHUB_REF" = refs/heads/sct/r5-integrated
. "$(cd "$(dirname "$0")" && pwd -P)/sct_authorized_github_ref.sh"
cd "$(git rev-parse --show-toplevel)"
export PGHOST=127.0.0.1 PGPORT=54322 PGDATABASE=postgres PGUSER=postgres PGPASSWORD=postgres
unset PGSERVICE PGSERVICEFILE PGHOSTADDR SCT_LOCAL_PG_ADMIN_DSN SUPABASE_ACCESS_TOKEN
migration="supabase/migrations/20261213005021_r54_legacy_summary_lateral.sql"
parked="$RUNNER_TEMP/r54_m83_parked.sql"
digest="7a335834a3e34a7a74795d8b985c8093440d40f4cad393dc96d83c91588b5256"
check_bytes() {
  printf '%s  %s\n' "$digest" "$1" | sha256sum -c - >/dev/null
  cmp -s supabase/ci/r54_m83_legacy_summary_release.sql "$1"
}
history() {
  local oid path count=0
  while read -r oid path; do
    test "$(git hash-object "$path")" = "$oid"
    count=$((count+1))
  done < supabase/ci/r54_m82_git_blobs.txt
  test "$count" -eq 82
}
psql_local() { psql -XAtqw -v ON_ERROR_STOP=1 "$@"; }
case "$1" in
 parked)
   check_bytes "$parked"
   test ! -e "$migration"
   ;;
 park)
   check_bytes "$migration"
   test ! -e "$parked"
   git ls-files --error-unmatch "$migration" >/dev/null
   mv -- "$migration" "$parked"
   echo 'PASS: R54 exact M83 parked for historical M82 and older gates'
   ;;
 restore)
   check_bytes "$parked"
   test ! -e "$migration"
   mv -- "$parked" "$migration"
   check_bytes "$migration"
   ;;
 installed)
   check_bytes "$migration"
   history
   test "$(psql_local -c 'SELECT count(*) FROM supabase_migrations.schema_migrations')" = 83
   test "$(psql_local -c "SELECT count(*) FROM supabase_migrations.schema_migrations WHERE version='20261213005021'")" = 1
   test "$(psql_local -c "SELECT count(*) FROM pg_policies WHERE schemaname='public' AND (tablename,policyname) IN (('passages','Authorized staff can view passages'),('event_passengers','Event staff can view event passengers'),('passage_passengers','Authorized staff can view passage passengers'),('passenger_days','Event staff can view passenger days')) AND cmd='SELECT' AND qual LIKE '%sct_financial_snapshot_executor%' AND qual LIKE '%events%'")" = 4
   test "$(psql_local -c "SELECT encode(sha256(convert_to(pg_get_viewdef('public.passage_financial_summary'::regclass,false),'UTF8')),'hex')")" = 22582739c31b6c9dc39c3256f89d80fb1a7819265d2d2b11ba043b87c7f93ebd
   echo 'PASS: R54 M83 checked-in migration installed with 82 exact historical files'
   ;;
 history)
   history
   ;;
 *) exit 2 ;;
esac
