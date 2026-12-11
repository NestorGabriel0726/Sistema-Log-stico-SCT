#!/usr/bin/env bash
# Exact CLI-generated checked-in upgrade 74 to 75, disposable stack only.
set -euo pipefail
umask 077
test "${GITHUB_ACTIONS:-}" = true
. "$(cd "$(dirname "$0")" && pwd -P)/sct_authorized_github_ref.sh"
export PGHOST=127.0.0.1 PGPORT=54322 PGDATABASE=postgres PGUSER=postgres PGPASSWORD=postgres
psql_local() { psql -XAtqw -v ON_ERROR_STOP=1 "$@"; }
test "$(psql_local -c 'SELECT count(*) FROM supabase_migrations.schema_migrations')" = 74
work="$(mktemp -d "$RUNNER_TEMP/r44-ppidx.XXXXXX")"
phase=local_context
trap 'rc=$?; if ((rc!=0)); then printf "R44_PPIDX_FAILURE phase=%s exit=%s\n" "$phase" "$rc"; for log in "$work"/{fault,install}.log; do if test -f "$log"; then grep -Eo "R44_PASSAGE_PASSENGERS_IDX_[A-Z_]+|SQLSTATE [0-9A-Z]{5}|(ERROR|FATAL): +[0-9A-Z]{5}:" "$log" | sort -u || true; fi; done; fi; if test -f "$work/original.sql"; then cp "$work/original.sql" "$migration"; fi; rm -rf "$work"; exit "$rc"' EXIT
test "$(psql_local -c "SELECT (current_user='postgres' AND current_database()='postgres')::int")" = 1
test "$(psql_local -c "SELECT count(*) FROM supabase_migrations.schema_migrations WHERE version='20261211001500'")" = 1
mapfile -t dbs < <(docker ps --format '{{.Names}}' | grep '^supabase_db_')
test "${#dbs[@]}" = 1
echo 'R44_PPIDX_STAGE local_context=ok'
phase=baseline_advisor
supabase db advisors --local --type security --level warn --fail-on none --output-format json > "$work/before.json" 2>"$work/before.err"
python3 tool/ci/r42_security_advisor_delta.py "$work/before.json" "$work/before.json"
phase=identity
migration="supabase/migrations/20261211004500_r44b2_passage_passengers_passage_idx.sql"
version="20261211004500"
git ls-files --error-unmatch "$migration" >/dev/null
printf '%s  %s\n' '26c1daf206fc777e4d5379e745bd1b69b87db1caafae147c1027c4ca5f64bd78' "$migration" | sha256sum -c -
cp "$migration" "$work/original.sql"
echo "R44_PPIDX_STAGE checked_in_version=$version"
phase=rollback_prepare
before_idx="$(psql_local -c "SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='public' AND c.relname='idx_passage_passengers_passage' AND c.relkind='i'")"
test "$before_idx" = 0
python3 - "$migration" <<'PY'
from pathlib import Path
import sys
path=Path(sys.argv[1])
data=path.read_bytes()
assert data.endswith(b'\nCOMMIT;\n')
path.write_bytes(data[:-len(b'COMMIT;\n')]+b"DO $fault$ BEGIN RAISE EXCEPTION USING ERRCODE='P0001',MESSAGE='R44_PASSAGE_PASSENGERS_IDX_ROLLBACK'; END $fault$;\nCOMMIT;\n")
PY
phase=rollback_execute
if supabase migration up --local > "$work/fault.log" 2>&1; then
  echo '::error::Expected R4.4B2c passage_passengers index rollback fault'
  exit 1
fi
phase=rollback_verify
grep -Fq 'R44_PASSAGE_PASSENGERS_IDX_ROLLBACK' "$work/fault.log"
grep -Fq 'SQLSTATE P0001' "$work/fault.log"
test "$(psql_local -c 'SELECT count(*) FROM supabase_migrations.schema_migrations')" = 74
test "$(psql_local -c "SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='public' AND c.relname='idx_passage_passengers_passage' AND c.relkind='i'")" = 0
cp "$work/original.sql" "$migration"
printf '%s  %s\n' '26c1daf206fc777e4d5379e745bd1b69b87db1caafae147c1027c4ca5f64bd78' "$migration" | sha256sum -c -
echo 'PASS: R4.4B2c passage_passengers index rollback preserved catalog and history'
phase=release_install
supabase migration up --local > "$work/install.log" 2>&1 || {
  echo '::error::R4.4B2c passage_passengers index migration failed (raw logs withheld)'
  grep -Eo 'R44_PASSAGE_PASSENGERS_IDX_[A-Z_]+|SQLSTATE [0-9A-Z]{5}|(ERROR|FATAL): +[0-9A-Z]{5}:' "$work/install.log" | sort -u || true
  exit 1
}
phase=release_catalog
test "$(psql_local -c 'SELECT count(*) FROM supabase_migrations.schema_migrations')" = 75
test "$(psql_local -c "SELECT count(*) FROM supabase_migrations.schema_migrations WHERE version='$version'")" = 1
test "$(psql_local -c "SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='public' AND c.relname='idx_passage_passengers_passage' AND c.relkind='i'")" = 1
phase=release_advisor
supabase db advisors --local --type security --level warn --fail-on none --output-format json > "$work/after.json" 2>"$work/after.err"
python3 tool/ci/r42_security_advisor_delta.py "$work/before.json" "$work/after.json"
printf 'R44_PPIDX_RELEASE_MIGRATION version=%s sha256=%s\n' "$version" "$(sha256sum "$migration" | cut -d' ' -f1)"
echo 'PASS: R4.4B2c CLI upgrade 74 to 75 passage_passengers(passage_id) index and advisor delta'
phase=complete
