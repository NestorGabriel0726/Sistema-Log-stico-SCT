#!/usr/bin/env bash
set -euo pipefail
umask 077
test "$GITHUB_ACTIONS" = true
test "$GITHUB_REF" = refs/heads/sct/r5-integrated
. "$(cd "$(dirname "$0")" && pwd -P)/sct_authorized_github_ref.sh"
cd "$(git rev-parse --show-toplevel)"
export PGHOST=127.0.0.1 PGPORT=54322 PGDATABASE=postgres PGUSER=postgres PGPASSWORD=postgres
unset PGSERVICE PGSERVICEFILE PGHOSTADDR SCT_LOCAL_PG_ADMIN_DSN SUPABASE_ACCESS_TOKEN
read -r version digest < supabase/ci/r54_m81_release_identity.txt
test "$version" = 20261212151320
test "$digest" = e8736e305d4915f487fd14301859201d6d9d951fb8a4f3b3cfee5d62cf3d5c52
migration="supabase/migrations/${version}_r54_receipt_gc.sql"
parked="$RUNNER_TEMP/r54_m81_parked.sql"
check_bytes() {
  printf '%s  %s\n' "$digest" "$1" | sha256sum -c - >/dev/null
  cmp -s supabase/ci/r54_m81_receipt_gc_release.sql "$1"
}
psql_local() { psql -XAtqw -v ON_ERROR_STOP=1 "$@"; }
case "$1" in
 park)
   check_bytes "$migration"
   test ! -e "$parked"
   git ls-files --error-unmatch "$migration" >/dev/null
   mv -- "$migration" "$parked"
   echo 'PASS: R54 exact M81 parked for historical M80 and older gates'
   ;;
 restore)
   check_bytes "$parked"
   test ! -e "$migration"
   mv -- "$parked" "$migration"
   check_bytes "$migration"
   ;;
 installed)
   check_bytes "$migration"
   test "$(psql_local -c 'SELECT count(*) FROM supabase_migrations.schema_migrations')" = 81
   test "$(psql_local -c "SELECT count(*) FROM supabase_migrations.schema_migrations WHERE version='$version'")" = 1
   test "$(psql_local -c "SELECT count(*) FROM supabase_migrations.schema_migrations WHERE version='20261212065635'")" = 1
   test "$(psql_local -c "SELECT (NOT push_enqueue_enabled AND NOT device_register_enabled)::int FROM sct_push_private.beta_policy WHERE singleton")" = 1
   echo "PASS: R54 checked-in M81 installed version=$version sha256=$digest"
   ;;
 path)
   check_bytes "$migration"
   printf '%s\n' "$migration"
   ;;
 *) exit 2 ;;
esac
