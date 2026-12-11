#!/usr/bin/env bash
# Exact checked-in upgrade 77→78 (Beta expand gate), disposable stack only.
set -euo pipefail
umask 077
test "${GITHUB_ACTIONS:-}" = true
. "$(cd "$(dirname "$0")" && pwd -P)/sct_authorized_github_ref.sh"
export PGHOST=127.0.0.1 PGPORT=54322 PGDATABASE=postgres PGUSER=postgres PGPASSWORD=postgres
psql_local() { psql -XAtqw -v ON_ERROR_STOP=1 "$@"; }
test "$(psql_local -c 'SELECT count(*) FROM supabase_migrations.schema_migrations')" = 77
work="$(mktemp -d "$RUNNER_TEMP/r36-beta-expand.XXXXXX")"
phase=local_context
trap 'rc=$?; if ((rc!=0)); then printf "R36_BETA_EXPAND_FAILURE phase=%s exit=%s\n" "$phase" "$rc"; fi; if test -f "$work/original.sql"; then cp "$work/original.sql" "$migration"; fi; rm -rf "$work"; exit "$rc"' EXIT
migration="supabase/migrations/20261211023000_beta_inapp_expand_gate.sql"
version="20261211023000"
git ls-files --error-unmatch "$migration" >/dev/null
printf '%s  %s\n' 'c41681d056f1eabb5b68d4f320980b412bff7690e7654003128ffeea27773ae2' "$migration" | sha256sum -c -
cp "$migration" "$work/original.sql"
phase=rollback_prepare
python3 - "$migration" <<'PY'
from pathlib import Path
import sys
path=Path(sys.argv[1])
data=path.read_bytes()
if not data.endswith(b'\n'):
  data += b'\n'
path.write_bytes(data + b"DO $fault$ BEGIN RAISE EXCEPTION USING ERRCODE='P0001',MESSAGE='R36_BETA_EXPAND_GATE_ROLLBACK'; END $fault$;\n")
PY
phase=rollback_execute
if supabase migration up --local > "$work/fault.log" 2>&1; then
  echo '::error::Expected Beta expand gate rollback fault'
  exit 1
fi
phase=rollback_verify
grep -Fq 'R36_BETA_EXPAND_GATE_ROLLBACK' "$work/fault.log"
grep -Fq 'SQLSTATE P0001' "$work/fault.log"
test "$(psql_local -c 'SELECT count(*) FROM supabase_migrations.schema_migrations')" = 77
cp "$work/original.sql" "$migration"
printf '%s  %s\n' 'c41681d056f1eabb5b68d4f320980b412bff7690e7654003128ffeea27773ae2' "$migration" | sha256sum -c -
phase=release_install
supabase migration up --local > "$work/install.log" 2>&1 || {
  echo '::error::Beta expand gate migration failed'
  grep -Eo 'R36_BETA_EXPAND_[A-Z_]+|SQLSTATE [0-9A-Z]{5}|(ERROR|FATAL): +[0-9A-Z]{5}:' "$work/install.log" | sort -u || true
  exit 1
}
phase=release_catalog
test "$(psql_local -c 'SELECT count(*) FROM supabase_migrations.schema_migrations')" = 78
test "$(psql_local -c "SELECT count(*) FROM supabase_migrations.schema_migrations WHERE version='$version'")" = 1
test "$(psql_local -c "SELECT (NOT push_enqueue_enabled AND NOT device_register_enabled)::int FROM sct_push_private.beta_policy WHERE singleton")" = 1
echo 'PASS: Beta expand gate migration 78 applied with fail-closed expand path'
