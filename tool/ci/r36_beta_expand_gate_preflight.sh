#!/usr/bin/env bash
# Exact checked-in upgrade 77→78 (Beta expand gate), disposable stack only.
# Proves P0001 rollback restores catalog+controls+outbox exactly to baseline.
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

# Reuse exactly the same full catalog and row snapshot before and after rollback.
capture_snapshot() {
  psql_local <<'SQL'
SELECT 'functions=' || jsonb_agg(to_jsonb(p) ORDER BY p.oid)::text
 FROM pg_proc p WHERE p.oid IN ('sct_push_private.expand_one(uuid)'::regprocedure,
 'sct_push_private.expand_batch(integer)'::regprocedure);
SELECT 'function_properties=' || jsonb_agg(to_jsonb(p)-'prosrc' ORDER BY p.oid)::text
 FROM pg_proc p WHERE p.oid IN ('sct_push_private.expand_one(uuid)'::regprocedure,
 'sct_push_private.expand_batch(integer)'::regprocedure);
SELECT 'expand_one_def=' || pg_get_functiondef('sct_push_private.expand_one(uuid)'::regprocedure);
SELECT 'expand_batch_def=' || pg_get_functiondef('sct_push_private.expand_batch(integer)'::regprocedure);
SELECT 'beta_policy=' || coalesce(jsonb_agg(to_jsonb(t) ORDER BY to_jsonb(t)::text),'[]'::jsonb)::text FROM sct_push_private.beta_policy t;
SELECT 'worker=' || coalesce(jsonb_agg(to_jsonb(t) ORDER BY to_jsonb(t)::text),'[]'::jsonb)::text FROM sct_push_private.worker_control t;
SELECT 'fid_allowlist=' || coalesce(jsonb_agg(to_jsonb(t) ORDER BY to_jsonb(t)::text),'[]'::jsonb)::text FROM sct_fid_private.allowlist t;
SELECT 'fid_control=' || coalesce(jsonb_agg(to_jsonb(t) ORDER BY to_jsonb(t)::text),'[]'::jsonb)::text FROM sct_fid_private.control t;
SELECT 'fid_scopes=' || coalesce(jsonb_agg(to_jsonb(t) ORDER BY to_jsonb(t)::text),'[]'::jsonb)::text FROM sct_fid_private.scopes t;
SELECT 'fid_challenges=' || coalesce(jsonb_agg(to_jsonb(t) ORDER BY to_jsonb(t)::text),'[]'::jsonb)::text FROM sct_fid_private.challenges t;
SELECT 'fid_proofs=' || coalesce(jsonb_agg(to_jsonb(t) ORDER BY to_jsonb(t)::text),'[]'::jsonb)::text FROM sct_fid_private.proofs t;
SELECT 'outbox=' || coalesce(jsonb_agg(to_jsonb(t) ORDER BY to_jsonb(t)::text),'[]'::jsonb)::text FROM sct_push_private.outbox t;
SELECT 'jobs=' || coalesce(jsonb_agg(to_jsonb(t) ORDER BY to_jsonb(t)::text),'[]'::jsonb)::text FROM sct_push_private.jobs t;
SELECT 'schema_versions=' || count(*)::text FROM supabase_migrations.schema_migrations;
SELECT 'has_v78=' || (count(*) FILTER (WHERE version='20261211023000'))::text FROM supabase_migrations.schema_migrations;
SQL
}
# Fixture: briefly open enqueue so emit materializes a real pending outbox root,
# then restore fail-closed policy. Failed 78 must leave that root untouched.
psql_local <<'SQL'
INSERT INTO auth.users(id,email) VALUES
 ('e3768000-0000-4000-8000-000000000001','beta-expand-pre@example.test')
 ON CONFLICT (id) DO NOTHING;
INSERT INTO public.profiles(id,email,full_name)
 SELECT id,email,email FROM auth.users WHERE id='e3768000-0000-4000-8000-000000000001'
 ON CONFLICT (id) DO NOTHING;
INSERT INTO public.congregations(id,name,city,state)
 VALUES ('e3768000-0000-4000-8000-000000000002','Beta Expand Pre','Salvador','BA')
 ON CONFLICT (id) DO NOTHING;
INSERT INTO public.congregation_members(congregation_id,user_id,role,status)
 SELECT 'e3768000-0000-4000-8000-000000000002','e3768000-0000-4000-8000-000000000001','ADMIN','ACTIVE'
 WHERE NOT EXISTS (
   SELECT 1 FROM public.congregation_members
   WHERE congregation_id='e3768000-0000-4000-8000-000000000002'
     AND user_id='e3768000-0000-4000-8000-000000000001');
UPDATE sct_push_private.beta_policy
   SET push_enqueue_enabled=true, device_register_enabled=false
 WHERE singleton;
SELECT sct_notification_private.emit(
  'e3768000-0000-4000-8000-000000000002',NULL,'ACCESS_CHANGED','ACCESS','{}',
  'beta:expand:preflight','e3768000-0000-4000-8000-000000000001');
UPDATE sct_push_private.beta_policy
   SET push_enqueue_enabled=false, device_register_enabled=false
 WHERE singleton;
-- Nontrivial fixture: M78 must close an open worker, clear its synthetic
-- lease, remove an allowlist row and disable FID. No destination or send.
UPDATE sct_push_private.worker_control SET circuit_open=false, opened_at=NULL,
  run_id='e3768000-0000-4000-8000-000000000003', run_until=clock_timestamp()+interval '60 seconds'
 WHERE singleton;
INSERT INTO sct_fid_private.allowlist(user_id,congregation_id,project,app,installation_id,key_hash,enabled)
VALUES ('e3768000-0000-4000-8000-000000000001','e3768000-0000-4000-8000-000000000002',
 'beta-fixture','test.sct.fixture','e3768000-0000-4000-8000-000000000004',repeat('a',64),false);
UPDATE sct_fid_private.control SET enabled=true WHERE singleton;
SQL
test "$(psql_local -c 'SELECT (NOT circuit_open AND run_id IS NOT NULL AND run_until IS NOT NULL)::int FROM sct_push_private.worker_control WHERE singleton')" = 1
test "$(psql_local -c 'SELECT count(*) FROM sct_fid_private.allowlist')" = 1
test "$(psql_local -c 'SELECT enabled::int FROM sct_fid_private.control WHERE singleton')" = 1
test "$(psql_local -c 'SELECT count(*) FROM sct_device_private.active_bindings')" = 0
# Resolve the disposable notification id for later exact checks.
psql_local -c "SELECT o.notification_id::text FROM sct_push_private.outbox o JOIN public.notifications n ON n.id=o.notification_id WHERE n.occurrence_key='beta:expand:preflight' AND o.state='pending'" >"$work/pending_id.txt"
test -s "$work/pending_id.txt"
PENDING_ID="$(tr -d '[:space:]' <"$work/pending_id.txt")"
export PENDING_ID
capture_snapshot >"$work/baseline_after_fixture.txt"
test "$(psql_local -c 'SELECT (NOT push_enqueue_enabled AND NOT device_register_enabled)::int FROM sct_push_private.beta_policy WHERE singleton')" = 1
test "$(psql_local -c "SELECT count(*) FROM sct_push_private.outbox WHERE notification_id='$PENDING_ID'::uuid AND state='pending'")" = 1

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
test "$(psql_local -c "SELECT count(*) FROM supabase_migrations.schema_migrations WHERE version='$version'")" = 0
capture_snapshot >"$work/after_fault.txt"
cmp -s "$work/baseline_after_fixture.txt" "$work/after_fault.txt" || {
  echo '::error::Beta expand rollback changed full catalog or data baseline'
  exit 1
}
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
# Both functions must contain the new gate and preserve all other catalog properties.
capture_snapshot >"$work/after_install.txt"
test "$(grep -F 'functions=' "$work/baseline_after_fixture.txt")" != "$(grep -F 'functions=' "$work/after_install.txt")"
for sig in 'expand_one(uuid)' 'expand_batch(integer)'; do
  test "$(psql_local -c "SELECT strpos(pg_get_functiondef('sct_push_private.$sig'::regprocedure),'push_enqueue_enabled')>0")" = t
done
for field in function_properties beta_policy outbox jobs; do
  test "$(grep -F "$field=" "$work/baseline_after_fixture.txt")" = "$(grep -F "$field=" "$work/after_install.txt")"
done
test "$(psql_local -c 'SELECT (circuit_open AND opened_at IS NOT NULL AND run_id IS NULL AND run_until IS NULL)::int FROM sct_push_private.worker_control WHERE singleton')" = 1
test "$(psql_local -c 'SELECT count(*) FROM sct_fid_private.allowlist')" = 0
test "$(psql_local -c 'SELECT (NOT enabled)::int FROM sct_fid_private.control WHERE singleton')" = 1
test "$(psql_local -c 'SELECT (sct_push_private.worker_acquire() IS NULL)::int')" = 1
# Historical pending outbox preserved after successful gate install.
test "$(psql_local -c "SELECT count(*) FROM sct_push_private.outbox WHERE notification_id='$PENDING_ID'::uuid AND state='pending'")" = 1
test "$(psql_local -c "SELECT sct_push_private.expand_one('$PENDING_ID'::uuid)")" = 0
test "$(psql_local -c "SELECT state FROM sct_push_private.outbox WHERE notification_id='$PENDING_ID'::uuid")" = pending
echo 'PASS: Beta expand gate migration 78 applied with fail-closed expand path'
echo 'PASS: Beta expand gate P0001 rollback restored catalog controls and outbox baseline'
echo 'PASS: Beta M78 full catalog and nontrivial data rollback exact'
