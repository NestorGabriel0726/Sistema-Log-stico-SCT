#!/usr/bin/env bash
set -euo pipefail
umask 077
test "$GITHUB_ACTIONS" = true
test "$GITHUB_REF" = refs/heads/sct/r5-integrated
. "$(cd "$(dirname "$0")" && pwd -P)/sct_authorized_github_ref.sh"
cd "$(git rev-parse --show-toplevel)"
export PGHOST=127.0.0.1 PGPORT=54322 PGDATABASE=postgres PGUSER=postgres PGPASSWORD=postgres
unset PGSERVICE PGSERVICEFILE PGHOSTADDR SCT_LOCAL_PG_ADMIN_DSN SUPABASE_ACCESS_TOKEN
read -r version digest < supabase/ci/r54_m80_release_identity.txt
test "$version" = 20261212065635
test "$digest" = 47977ad6de3b1d433135cce2d359b0ff2cc7ec1222d22f16e958dc5fb40158a1
migration="supabase/migrations/${version}_r54_capture_generic_plan.sql"
parked="$RUNNER_TEMP/r54_m80_parked.sql"
check_bytes() {
  printf '%s  %s\n' "$digest" "$1" | sha256sum -c - >/dev/null
  sed -e '/^BEGIN;$/d' -e '/^COMMIT;$/d' -e '/^\\echo /d' supabase/ci/r54_capture_generic_candidate.sql | cmp -s - "$1"
}
psql_local() { psql -XAtqw -v ON_ERROR_STOP=1 "$@"; }
case "$1" in
 park)
   check_bytes "$migration"
   test ! -e "$parked"
   git ls-files --error-unmatch "$migration" >/dev/null
   mv -- "$migration" "$parked"
   echo 'PASS: R54 exact M80 parked for historical M79 and older gates'
   ;;
 restore)
   check_bytes "$parked"
   test ! -e "$migration"
   mv -- "$parked" "$migration"
   check_bytes "$migration"
   ;;
 installed)
   check_bytes "$migration"
   test "$(count=$(psql_local -c 'SELECT count(*) FROM supabase_migrations.schema_migrations'); echo "$count")" = 80
   test "$(psql_local -c "SELECT count(*) FROM supabase_migrations.schema_migrations WHERE version='$version'")" = 1
   test "$(psql_local -c "SELECT (p.proconfig=ARRAY['search_path=\"\"','plan_cache_mode=force_generic_plan']::text[] AND p.prosecdef AND r.rolname='sct_financial_snapshot_executor' AND NOT r.rolcanlogin AND NOT r.rolbypassrls AND NOT r.rolsuper)::int FROM pg_proc p JOIN pg_roles r ON r.oid=p.proowner WHERE p.oid='sct_financial_snapshot_private.open_snapshot(uuid,uuid,uuid)'::regprocedure")" = 1
   echo "PASS: R54 checked-in M80 installed version=$version sha256=$digest"
   ;;
 path)
   check_bytes "$migration"
   printf '%s\n' "$migration"
   ;;
 *) exit 2 ;;
esac
