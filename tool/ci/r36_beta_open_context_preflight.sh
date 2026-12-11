#!/usr/bin/env bash
# Exact checked-in upgrade 76→77 (Beta open_context block), disposable stack only.
# Prior 76 migrations stay byte-intact; this proves successor rollback + install.
set -euo pipefail
umask 077
test "${GITHUB_ACTIONS:-}" = true
. "$(cd "$(dirname "$0")" && pwd -P)/sct_authorized_github_ref.sh"
export PGHOST=127.0.0.1 PGPORT=54322 PGDATABASE=postgres PGUSER=postgres PGPASSWORD=postgres
psql_local() { psql -XAtqw -v ON_ERROR_STOP=1 "$@"; }
test "$(psql_local -c 'SELECT count(*) FROM supabase_migrations.schema_migrations')" = 76
work="$(mktemp -d "$RUNNER_TEMP/r36-beta-open.XXXXXX")"
phase=local_context
trap 'rc=$?; if ((rc!=0)); then printf "R36_BETA_OPEN_FAILURE phase=%s exit=%s\n" "$phase" "$rc"; fi; if test -f "$work/original.sql"; then cp "$work/original.sql" "$migration"; fi; rm -rf "$work"; exit "$rc"' EXIT
migration="supabase/migrations/20261211020000_beta_inapp_open_context_block.sql"
version="20261211020000"
git ls-files --error-unmatch "$migration" >/dev/null
printf '%s  %s\n' '408ae6b73dfbc71f260345ce5fc8eac99288792a2f3abd8807b1b310cc2bba90' "$migration" | sha256sum -c -
cp "$migration" "$work/original.sql"
phase=rollback_prepare
python3 - "$migration" <<'PY'
from pathlib import Path
import sys
path=Path(sys.argv[1])
data=path.read_bytes()
if not data.endswith(b'\n'):
  data += b'\n'
path.write_bytes(data + b"DO $fault$ BEGIN RAISE EXCEPTION USING ERRCODE='P0001',MESSAGE='R36_BETA_OPEN_CONTEXT_ROLLBACK'; END $fault$;\n")
PY
phase=rollback_execute
if supabase migration up --local > "$work/fault.log" 2>&1; then
  echo '::error::Expected Beta open_context rollback fault'
  exit 1
fi
phase=rollback_verify
grep -Fq 'R36_BETA_OPEN_CONTEXT_ROLLBACK' "$work/fault.log"
grep -Fq 'SQLSTATE P0001' "$work/fault.log"
test "$(psql_local -c 'SELECT count(*) FROM supabase_migrations.schema_migrations')" = 76
cp "$work/original.sql" "$migration"
printf '%s  %s\n' '408ae6b73dfbc71f260345ce5fc8eac99288792a2f3abd8807b1b310cc2bba90' "$migration" | sha256sum -c -
phase=release_install
supabase migration up --local > "$work/install.log" 2>&1 || {
  echo '::error::Beta open_context migration failed'
  grep -Eo 'R36_BETA_OPEN_[A-Z_]+|SQLSTATE [0-9A-Z]{5}|(ERROR|FATAL): +[0-9A-Z]{5}:' "$work/install.log" | sort -u || true
  exit 1
}
phase=release_catalog
test "$(psql_local -c 'SELECT count(*) FROM supabase_migrations.schema_migrations')" = 77
test "$(psql_local -c "SELECT count(*) FROM supabase_migrations.schema_migrations WHERE version='$version'")" = 1
test "$(psql_local -c "SELECT (NOT push_enqueue_enabled AND NOT device_register_enabled)::int FROM sct_push_private.beta_policy WHERE singleton")" = 1
test "$(psql_local -c "SELECT NOT has_function_privilege('authenticated','public.open_notification_device_context_impl(uuid)','EXECUTE')")" = t
echo 'PASS: Beta open_context block migration 77 applied with fail-closed open path'
