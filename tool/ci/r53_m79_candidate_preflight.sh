#!/usr/bin/env bash
# C2/C4 isolated preflight only. Never install the candidate persistently.
set -euo pipefail
umask 077
test "${GITHUB_ACTIONS:-}" = true
test "${GITHUB_REF:-}" = refs/heads/sct/r5-integrated
. "$(cd "$(dirname "$0")" && pwd -P)/sct_authorized_github_ref.sh"
export PGHOST=127.0.0.1 PGPORT=54322 PGDATABASE=postgres PGUSER=postgres PGPASSWORD=postgres
unset PGSERVICE PGSERVICEFILE PGHOSTADDR
cd "$(git rev-parse --show-toplevel)"
work="$(mktemp -d "$RUNNER_TEMP/r53-candidate.XXXXXX")"
trap 'rm -rf "$work"' EXIT
psql_local() { psql -XAtqw -v ON_ERROR_STOP=1 "$@"; }
test "$(psql_local -c 'SELECT count(*) FROM supabase_migrations.schema_migrations')" = 78
test "$(psql_local -c "SELECT (to_regprocedure('public.passenger_occupies_seat(public.passenger_category,date,date,integer)') IS NULL)::int")" = 1
if ! psql_local -f supabase/ci/r53_m79_candidate_preflight.sql > "$work/result.log" 2>&1; then
  # Print only fixed error labels/line numbers, not data or query payloads.
  grep -Eo '(ERROR|FATAL):[^[:cntrl:]]*(R53_[A-Z0-9_]+|CAPACITY_LESS_THAN_OCCUPANCY|VEHICLE_FULL|ACTIVE_ALLOCATION_SEAT_CATEGORY_CHANGE)|R53_[A-Z0-9_]+|PASS: R53 [^[:cntrl:]]+' "$work/result.log" | cut -c1-220 || true
  grep -Eo 'psql:[^:]+:[0-9]+: ERROR:' "$work/result.log" || true
  exit 1
fi
# Precisely two intended P0001 errors; no other unnoticed SQL error.
test "$(grep -c 'ERROR:' "$work/result.log")" = 2
grep -Eq 'ERROR:[[:space:]]+R53_M79_EXISTING_CAPACITY_EXCEEDED$' "$work/result.log"
grep -Eq 'ERROR:[[:space:]]+R53_M79_FORCED_ROLLBACK$' "$work/result.log"
for marker in \
 'PASS: R53 incompatible M78 fixture rejected and rollback exact' \
 'PASS: R53 candidate contextual SQL installed six routines and invoker view' \
 'PASS: R53 contextual SQL boundary capacity family relocation zero-fare and exact cents' \
 'PASS: R53 invalid civil context rejected on registration passenger and event edits' \
 'PASS: R53 successful candidate forced P0001 rollback restored exact M78 catalog and rows' \
 'PASS: R53 C2 candidate preflight transaction fully rolled back'; do
  grep -Fq "$marker" "$work/result.log"
  echo "$marker"
done
test "$(psql_local -c 'SELECT count(*) FROM supabase_migrations.schema_migrations')" = 78
test "$(psql_local -c "SELECT (to_regprocedure('public.passenger_occupies_seat(public.passenger_category,date,date,integer)') IS NULL)::int")" = 1
test "$(psql_local -c "SELECT (NOT push_enqueue_enabled AND NOT device_register_enabled)::int FROM sct_push_private.beta_policy WHERE singleton")" = 1
test "$(psql_local -c "SELECT count(*) FROM public.congregations WHERE id='e1340000-0000-4000-8000-000000000003'")" = 0
test "$(psql_local -c \"SELECT (to_regprocedure('public.trg_r53_validate_colo_context()') IS NULL)::int\")" = 1
echo 'PASS: R53 candidate no persistent schema or fixture mutation; M78 and Push OFF retained'
