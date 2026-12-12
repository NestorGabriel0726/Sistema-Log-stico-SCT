#!/usr/bin/env bash
set -euo pipefail
umask 077
test "$GITHUB_ACTIONS" = true
test "$GITHUB_REF" = refs/heads/sct/r5-integrated
. "$(cd "$(dirname "$0")" && pwd -P)/sct_authorized_github_ref.sh"
cd "$(git rev-parse --show-toplevel)"
export PGHOST=127.0.0.1 PGPORT=54322 PGDATABASE=postgres PGUSER=postgres PGPASSWORD=postgres
unset PGSERVICE PGSERVICEFILE PGHOSTADDR SCT_LOCAL_PG_ADMIN_DSN SUPABASE_ACCESS_TOKEN
migration="supabase/migrations/20261212212959_r54_financial_identity_sets.sql"
parked="$RUNNER_TEMP/r54_m82_parked.sql"
digest="16ed9b5adf72e2f7c13c5baf50533229b295490e19d5584118a5a1c771222922"
check_bytes() {
  printf '%s  %s\n' "$digest" "$1" | sha256sum -c - >/dev/null
  cmp -s supabase/ci/r54_m82_identity_release.sql "$1"
}
history() {
  local oid path count=0
  while read -r oid path; do
    test "$(git hash-object "$path")" = "$oid"
    count=$((count+1))
  done < supabase/ci/r54_m81_git_blobs.txt
  test "$count" -eq 81
}
psql_local() { psql -XAtqw -v ON_ERROR_STOP=1 "$@"; }
case "$1" in
 park)
   check_bytes "$migration"
   test ! -e "$parked"
   git ls-files --error-unmatch "$migration" >/dev/null
   mv -- "$migration" "$parked"
   echo 'PASS: R54 exact M82 parked for historical M81 and older gates'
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
   test "$(psql_local -c 'SELECT count(*) FROM supabase_migrations.schema_migrations')" = 82
   test "$(psql_local -c "SELECT count(*) FROM supabase_migrations.schema_migrations WHERE version='20261212212959'")" = 1
   test "$(psql_local -c "SELECT count(*) FROM pg_policies WHERE schemaname='public' AND (tablename,policyname) IN (('passages','Authorized staff can view passages'),('event_passengers','Event staff can view event passengers'),('passage_passengers','Authorized staff can view passage passengers'),('passenger_days','Event staff can view passenger days')) AND cmd='SELECT' AND qual LIKE '%sct_financial_snapshot_executor%' AND qual LIKE '%events%'")" = 4
   echo 'PASS: R54 M82 checked-in migration installed with 81 exact historical files'
   ;;
 history)
   history
   ;;
 *) exit 2 ;;
esac
