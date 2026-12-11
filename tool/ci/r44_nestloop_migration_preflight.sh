#!/usr/bin/env bash
# Exact CLI-generated checked-in upgrade 73 to 74, disposable stack only.
set -euo pipefail
umask 077
test "${GITHUB_ACTIONS:-}" = true
# Exact two-branch allowlist; identity control retained, no wildcards.
. "$(cd "$(dirname "$0")" && pwd -P)/sct_authorized_github_ref.sh"
export PGHOST=127.0.0.1 PGPORT=54322 PGDATABASE=postgres PGUSER=postgres PGPASSWORD=postgres
psql_local() { psql -XAtqw -v ON_ERROR_STOP=1 "$@"; }
test "$(psql_local -c 'SELECT count(*) FROM supabase_migrations.schema_migrations')" = 73
work="$(mktemp -d "$RUNNER_TEMP/r44-nestloop.XXXXXX")"
phase=cli_help
trap 'rc=$?; if ((rc!=0)); then printf "R44_NESTLOOP_FAILURE phase=%s exit=%s\n" "$phase" "$rc"; for log in "$work"/{fault,install,before,after}.log "$work"/{before,after}.err; do if test -f "$log"; then grep -Eo "R44_NESTLOOP_[A-Z_]+|SQLSTATE [0-9A-Z]{5}|(ERROR|FATAL): +[0-9A-Z]{5}:|unknown flag: --local|permission denied|must be owner" "$log" | sort -u || true; fi; done; fi; if test -f "$work/original.sql"; then cp "$work/original.sql" "$migration"; fi; rm -rf "$work"; exit "$rc"' EXIT
phase=local_context
test "$(psql_local -c "SELECT (current_user='postgres' AND current_database()='postgres')::int")" = 1
test "$(psql_local -c "SELECT count(*) FROM supabase_migrations.schema_migrations WHERE version='20261210161937'")" = 1
mapfile -t dbs < <(docker ps --format '{{.Names}}' | grep '^supabase_db_')
test "${#dbs[@]}" = 1
echo 'R44_NESTLOOP_STAGE local_context=ok'
phase=baseline_advisor
supabase db advisors --local --type security --level warn --fail-on none --output-format json > "$work/before.json" 2>"$work/before.err"
python3 tool/ci/r42_security_advisor_delta.py "$work/before.json" "$work/before.json"
echo 'R44_NESTLOOP_STAGE baseline_advisor=ok'
phase=identity
migration="supabase/migrations/20261211001500_r44b2_capture_nestloop.sql"
version="20261211001500"
git ls-files --error-unmatch "$migration" >/dev/null
printf '%s  %s\n' '27b54327aee86dc8cddec94cb87b4f942876c24c1c7ba2a699713e596257f243' "$migration" | sha256sum -c -
cp "$migration" "$work/original.sql"
echo "R44_NESTLOOP_STAGE checked_in_version=$version"
phase=rollback_prepare
catalog_digest() {
  psql_local -c "SELECT encode(sha256(convert_to(jsonb_build_array((SELECT to_jsonb(p) FROM pg_proc p WHERE p.oid='sct_financial_snapshot_private.open_snapshot(uuid,uuid,uuid)'::regprocedure),(SELECT to_jsonb(n) FROM pg_namespace n WHERE n.nspname='sct_financial_snapshot_private'),(SELECT to_jsonb(r) FROM pg_roles r WHERE r.rolname='sct_financial_snapshot_executor'))::text,'UTF8')),'hex')"
}
before="$(catalog_digest)"
[[ "$before" =~ ^[a-f0-9]{64}$ ]]
python3 - "$migration" <<'PY'
from pathlib import Path
import sys
path=Path(sys.argv[1])
data=path.read_bytes()
assert data.endswith(b'\nCOMMIT;\n')
path.write_bytes(data[:-len(b'COMMIT;\n')]+b"DO $fault$ BEGIN RAISE EXCEPTION USING ERRCODE='P0001',MESSAGE='R44_NESTLOOP_RELEASE_ROLLBACK'; END $fault$;\nCOMMIT;\n")
PY
phase=rollback_execute
if supabase migration up --local > "$work/fault.log" 2>&1; then
  echo '::error::Expected R4.4B2c rollback fault'
  exit 1
fi
phase=rollback_verify
grep -Fq 'R44_NESTLOOP_RELEASE_ROLLBACK' "$work/fault.log"
grep -Fq 'SQLSTATE P0001' "$work/fault.log"
test "$(psql_local -c 'SELECT count(*) FROM supabase_migrations.schema_migrations')" = 73
test "$(catalog_digest)" = "$before"
cp "$work/original.sql" "$migration"
printf '%s  %s\n' '27b54327aee86dc8cddec94cb87b4f942876c24c1c7ba2a699713e596257f243' "$migration" | sha256sum -c -
echo 'PASS: R4.4B2c exact CLI migration rollback preserved catalog and history'
phase=release_install
supabase migration up --local > "$work/install.log" 2>&1 || {
  echo '::error::R4.4B2c nest-loop migration failed (raw logs withheld)'
  grep -Eo 'R44_NESTLOOP_[A-Z_]+|SQLSTATE [0-9A-Z]{5}|(ERROR|FATAL): +[0-9A-Z]{5}:' "$work/install.log" | sort -u || true
  exit 1
}
phase=release_catalog
test "$(psql_local -c 'SELECT count(*) FROM supabase_migrations.schema_migrations')" = 74
test "$(psql_local -c "SELECT count(*) FROM supabase_migrations.schema_migrations WHERE version='$version'")" = 1
test "$(psql_local -c "SELECT has_schema_privilege('sct_financial_snapshot_executor','sct_financial_snapshot_private','CREATE')")" = f
test "$(catalog_digest)" != "$before"
phase=release_advisor
supabase db advisors --local --type security --level warn --fail-on none --output-format json > "$work/after.json" 2>"$work/after.err"
python3 tool/ci/r42_security_advisor_delta.py "$work/before.json" "$work/after.json"
printf 'R44_NESTLOOP_RELEASE_MIGRATION version=%s sha256=%s\n' "$version" "$(sha256sum "$migration" | cut -d' ' -f1)"
printf '%s  %s\n' '27b54327aee86dc8cddec94cb87b4f942876c24c1c7ba2a699713e596257f243' "$migration" | sha256sum -c -
echo 'PASS: R4.4B2c CLI upgrade 73 to 74 catalog identity and advisor delta'
phase=complete
