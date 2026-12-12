#!/usr/bin/env bash
# Last SQL gate only; committed candidate state never leaves the disposable stack.
set -euo pipefail
umask 077
test "$GITHUB_ACTIONS" = true
test "$GITHUB_REF" = refs/heads/sct/r5-integrated
. "$(cd "$(dirname "$0")" && pwd -P)/sct_authorized_github_ref.sh"
cd "$(git rev-parse --show-toplevel)"
export PGHOST=127.0.0.1 PGPORT=54322 PGDATABASE=postgres PGUSER=postgres PGPASSWORD=postgres
unset PGSERVICE PGSERVICEFILE PGHOSTADDR SCT_LOCAL_PG_ADMIN_DSN
psql_local() { psql -XAtqw -v ON_ERROR_STOP=1 "$@"; }
verify_m78() {
  test "$(psql_local -c 'SELECT count(*) FROM supabase_migrations.schema_migrations')" = 78 || return 1
  test "$(psql_local -c "SELECT (to_regprocedure('public.passenger_occupies_seat(public.passenger_category,date,date,integer)') IS NULL AND to_regprocedure('public.trg_r53_validate_colo_context()') IS NULL)::int")" = 1 || return 1
  test "$(psql_local -c "SELECT (NOT push_enqueue_enabled AND NOT device_register_enabled)::int FROM sct_push_private.beta_policy WHERE singleton")" = 1 || return 1
  test "$(psql_local -c "SELECT count(*) FROM public.congregations WHERE id::text ~ '^e13[5-9]0000-'")" = 0 || return 1
}
restore_m78() {
  local rc=$?
  trap - EXIT
  if supabase db reset --local --no-seed > "$RUNNER_TEMP/r53_c5_restore.log" 2>&1 && verify_m78; then
    echo 'PASS: R53 C5 clean M78 restored after committed multi-session tests'
  else
    echo '::error::R53 C5 disposable clean restoration failed'
    exit 1
  fi
  exit "$rc"
}
# All accumulated SQL gates ran before this point. Reset to clean M78 for
# the candidate compatibility check (historical fixtures intentionally differ).
trap restore_m78 EXIT
supabase db reset --local --no-seed > "$RUNNER_TEMP/r53_c5_reset.log" 2>&1
verify_m78
psql_local -f supabase/ci/r53_contextual_colo_seat_occupancy_candidate.sql
export SCT_R53_DISPOSABLE_CI=1
python3 supabase/tests/concurrency/r53_contextual_colo_concurrency_test.py | tee "$RUNNER_TEMP/r53_c5.log"
for marker in \
  'threshold first rejects newly seat-consuming Colo' \
  'allocation first rejects incompatible threshold change' \
  'two paid Colos compete for one seat without overbooking' \
  'date first rejects invalid concurrent registration' \
  'registration first rejects incompatible date change'; do
  test "$(grep -Fxc "PASS: R53 C5 $marker" "$RUNNER_TEMP/r53_c5.log")" = 1
done
