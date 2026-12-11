#!/usr/bin/env bash
# Exact checked-in upgrade 75→76 (Beta Push suspend), disposable stack only.
set -euo pipefail
umask 077
test "${GITHUB_ACTIONS:-}" = true
. "$(cd "$(dirname "$0")" && pwd -P)/sct_authorized_github_ref.sh"
export PGHOST=127.0.0.1 PGPORT=54322 PGDATABASE=postgres PGUSER=postgres PGPASSWORD=postgres
psql_local() { psql -XAtqw -v ON_ERROR_STOP=1 "$@"; }
test "$(psql_local -c 'SELECT count(*) FROM supabase_migrations.schema_migrations')" = 75
work="$(mktemp -d "$RUNNER_TEMP/r36-beta-push.XXXXXX")"
phase=local_context
trap 'rc=$?; if ((rc!=0)); then printf "R36_BETA_PUSH_FAILURE phase=%s exit=%s\n" "$phase" "$rc"; fi; if test -f "$work/original.sql"; then cp "$work/original.sql" "$migration"; fi; rm -rf "$work"; exit "$rc"' EXIT
migration="supabase/migrations/20261211013000_beta_inapp_push_suspend.sql"
version="20261211013000"
git ls-files --error-unmatch "$migration" >/dev/null
printf '%s  %s\n' '4818a450291af0e44277e49ec7a324fecc61a99c5e0798a09b484e8ab07af1ee' "$migration" | sha256sum -c -
cp "$migration" "$work/original.sql"
phase=rollback_prepare
python3 - "$migration" <<'PY'
from pathlib import Path
import sys
path=Path(sys.argv[1])
data=path.read_bytes()
if not data.endswith(b'\n'):
  data += b'\n'
path.write_bytes(data + b"DO $fault$ BEGIN RAISE EXCEPTION USING ERRCODE='P0001',MESSAGE='R36_BETA_PUSH_SUSPEND_ROLLBACK'; END $fault$;\n")
PY
phase=rollback_execute
if supabase migration up --local > "$work/fault.log" 2>&1; then
  echo '::error::Expected Beta Push suspend rollback fault'
  exit 1
fi
phase=rollback_verify
grep -Fq 'R36_BETA_PUSH_SUSPEND_ROLLBACK' "$work/fault.log"
grep -Fq 'SQLSTATE P0001' "$work/fault.log"
test "$(psql_local -c 'SELECT count(*) FROM supabase_migrations.schema_migrations')" = 75
cp "$work/original.sql" "$migration"
printf '%s  %s\n' '4818a450291af0e44277e49ec7a324fecc61a99c5e0798a09b484e8ab07af1ee' "$migration" | sha256sum -c -
phase=release_install
supabase migration up --local > "$work/install.log" 2>&1 || {
  echo '::error::Beta Push suspend migration failed'
  grep -Eo 'R36_BETA_PUSH_[A-Z_]+|SQLSTATE [0-9A-Z]{5}|(ERROR|FATAL): +[0-9A-Z]{5}:' "$work/install.log" | sort -u || true
  exit 1
}
phase=release_catalog
test "$(psql_local -c 'SELECT count(*) FROM supabase_migrations.schema_migrations')" = 76
test "$(psql_local -c "SELECT count(*) FROM supabase_migrations.schema_migrations WHERE version='$version'")" = 1
test "$(psql_local -c "SELECT (NOT push_enqueue_enabled AND NOT device_register_enabled)::int FROM sct_push_private.beta_policy WHERE singleton")" = 1
test "$(psql_local -c 'SELECT circuit_open::int FROM sct_push_private.worker_control WHERE singleton')" = 1
echo 'PASS: Beta in-app Push suspend migration 76 applied with fail-closed policy'
