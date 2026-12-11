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

# Deterministic baseline of catalog, ACLs, controls, and outbox before fault.
phase=baseline_capture
psql_local <<'SQL' >"$work/baseline_catalog.txt"
SELECT 'expand_one_def=' || md5(pg_get_functiondef('sct_push_private.expand_one(uuid)'::regprocedure));
SELECT 'expand_batch_def=' || md5(pg_get_functiondef('sct_push_private.expand_batch(integer)'::regprocedure));
SELECT 'expand_one_owner=' || r.rolname
  FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
  JOIN pg_roles r ON r.oid=p.proowner
 WHERE n.nspname='sct_push_private' AND p.proname='expand_one';
SELECT 'expand_batch_owner=' || r.rolname
  FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
  JOIN pg_roles r ON r.oid=p.proowner
 WHERE n.nspname='sct_push_private' AND p.proname='expand_batch';
SELECT 'expand_one_secdef=' || p.prosecdef::text || ' search=' || coalesce(pg_get_function_identity_arguments(p.oid),'')
  FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
 WHERE n.nspname='sct_push_private' AND p.proname='expand_one';
SELECT 'expand_one_acl_auth=' || has_function_privilege('authenticated','sct_push_private.expand_one(uuid)','EXECUTE')::text;
SELECT 'expand_one_acl_anon=' || has_function_privilege('anon','sct_push_private.expand_one(uuid)','EXECUTE')::text;
SELECT 'expand_one_acl_service=' || has_function_privilege('service_role','sct_push_private.expand_one(uuid)','EXECUTE')::text;
SELECT 'expand_batch_acl_auth=' || has_function_privilege('authenticated','sct_push_private.expand_batch(integer)','EXECUTE')::text;
SELECT 'beta_policy=' || push_enqueue_enabled::text || ',' || device_register_enabled::text
  FROM sct_push_private.beta_policy WHERE singleton;
SELECT 'worker=' || circuit_open::text || ',' || coalesce(run_id::text,'') || ',' || coalesce(run_until::text,'')
  FROM sct_push_private.worker_control WHERE singleton;
SELECT 'fid_allowlist=' || count(*)::text FROM sct_fid_private.allowlist;
SELECT 'fid_enabled=' || enabled::text FROM sct_fid_private.control WHERE singleton;
SELECT 'outbox_digest=' || coalesce(md5(string_agg(notification_id::text || ':' || state, ',' ORDER BY notification_id)),'empty')
  FROM sct_push_private.outbox;
SELECT 'outbox_count=' || count(*)::text FROM sct_push_private.outbox;
SELECT 'schema_versions=' || count(*)::text FROM supabase_migrations.schema_migrations;
SELECT 'has_v78=' || (count(*) FILTER (WHERE version='20261211023000'))::text
  FROM supabase_migrations.schema_migrations;
SQL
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
SQL
# Resolve the disposable notification id for later exact checks.
psql_local -c "SELECT o.notification_id::text FROM sct_push_private.outbox o JOIN public.notifications n ON n.id=o.notification_id WHERE n.occurrence_key='beta:expand:preflight' AND o.state='pending'" >"$work/pending_id.txt"
test -s "$work/pending_id.txt"
PENDING_ID="$(tr -d '[:space:]' <"$work/pending_id.txt")"
export PENDING_ID
# Full catalog+controls+outbox snapshot after fixture (fail-closed restored).
psql_local <<SQL >"$work/baseline_after_fixture.txt"
SELECT 'expand_one_def=' || md5(pg_get_functiondef('sct_push_private.expand_one(uuid)'::regprocedure));
SELECT 'expand_batch_def=' || md5(pg_get_functiondef('sct_push_private.expand_batch(integer)'::regprocedure));
SELECT 'expand_one_owner=' || r.rolname
  FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
  JOIN pg_roles r ON r.oid=p.proowner
 WHERE n.nspname='sct_push_private' AND p.proname='expand_one';
SELECT 'expand_batch_owner=' || r.rolname
  FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
  JOIN pg_roles r ON r.oid=p.proowner
 WHERE n.nspname='sct_push_private' AND p.proname='expand_batch';
SELECT 'expand_one_secdef=' || p.prosecdef::text || ' search=' || coalesce(pg_get_function_identity_arguments(p.oid),'')
  FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
 WHERE n.nspname='sct_push_private' AND p.proname='expand_one';
SELECT 'expand_one_acl_auth=' || has_function_privilege('authenticated','sct_push_private.expand_one(uuid)','EXECUTE')::text;
SELECT 'expand_one_acl_anon=' || has_function_privilege('anon','sct_push_private.expand_one(uuid)','EXECUTE')::text;
SELECT 'expand_one_acl_service=' || has_function_privilege('service_role','sct_push_private.expand_one(uuid)','EXECUTE')::text;
SELECT 'expand_batch_acl_auth=' || has_function_privilege('authenticated','sct_push_private.expand_batch(integer)','EXECUTE')::text;
SELECT 'beta_policy=' || push_enqueue_enabled::text || ',' || device_register_enabled::text
  FROM sct_push_private.beta_policy WHERE singleton;
SELECT 'worker=' || circuit_open::text || ',' || coalesce(run_id::text,'') || ',' || coalesce(run_until::text,'')
  FROM sct_push_private.worker_control WHERE singleton;
SELECT 'fid_allowlist=' || count(*)::text FROM sct_fid_private.allowlist;
SELECT 'fid_enabled=' || enabled::text FROM sct_fid_private.control WHERE singleton;
SELECT 'outbox_digest=' || coalesce(md5(string_agg(notification_id::text || ':' || state, ',' ORDER BY notification_id)),'empty')
  FROM sct_push_private.outbox;
SELECT 'outbox_count=' || count(*)::text FROM sct_push_private.outbox;
SELECT 'pending_row=' || count(*)::text FROM sct_push_private.outbox
 WHERE notification_id='$PENDING_ID'::uuid AND state='pending';
SELECT 'schema_versions=' || count(*)::text FROM supabase_migrations.schema_migrations;
SELECT 'has_v78=' || (count(*) FILTER (WHERE version='20261211023000'))::text
  FROM supabase_migrations.schema_migrations;
SQL
test "$(grep -F 'pending_row=1' "$work/baseline_after_fixture.txt")" = 'pending_row=1'
test "$(grep -F 'beta_policy=false,false' "$work/baseline_after_fixture.txt")" = 'beta_policy=false,false'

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
psql_local <<SQL >"$work/after_fault.txt"
SELECT 'expand_one_def=' || md5(pg_get_functiondef('sct_push_private.expand_one(uuid)'::regprocedure));
SELECT 'expand_batch_def=' || md5(pg_get_functiondef('sct_push_private.expand_batch(integer)'::regprocedure));
SELECT 'expand_one_owner=' || r.rolname
  FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
  JOIN pg_roles r ON r.oid=p.proowner
 WHERE n.nspname='sct_push_private' AND p.proname='expand_one';
SELECT 'expand_batch_owner=' || r.rolname
  FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
  JOIN pg_roles r ON r.oid=p.proowner
 WHERE n.nspname='sct_push_private' AND p.proname='expand_batch';
SELECT 'expand_one_secdef=' || p.prosecdef::text || ' search=' || coalesce(pg_get_function_identity_arguments(p.oid),'')
  FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
 WHERE n.nspname='sct_push_private' AND p.proname='expand_one';
SELECT 'expand_one_acl_auth=' || has_function_privilege('authenticated','sct_push_private.expand_one(uuid)','EXECUTE')::text;
SELECT 'expand_one_acl_anon=' || has_function_privilege('anon','sct_push_private.expand_one(uuid)','EXECUTE')::text;
SELECT 'expand_one_acl_service=' || has_function_privilege('service_role','sct_push_private.expand_one(uuid)','EXECUTE')::text;
SELECT 'expand_batch_acl_auth=' || has_function_privilege('authenticated','sct_push_private.expand_batch(integer)','EXECUTE')::text;
SELECT 'beta_policy=' || push_enqueue_enabled::text || ',' || device_register_enabled::text
  FROM sct_push_private.beta_policy WHERE singleton;
SELECT 'worker=' || circuit_open::text || ',' || coalesce(run_id::text,'') || ',' || coalesce(run_until::text,'')
  FROM sct_push_private.worker_control WHERE singleton;
SELECT 'fid_allowlist=' || count(*)::text FROM sct_fid_private.allowlist;
SELECT 'fid_enabled=' || enabled::text FROM sct_fid_private.control WHERE singleton;
SELECT 'outbox_digest=' || coalesce(md5(string_agg(notification_id::text || ':' || state, ',' ORDER BY notification_id)),'empty')
  FROM sct_push_private.outbox;
SELECT 'outbox_count=' || count(*)::text FROM sct_push_private.outbox;
SELECT 'pending_row=' || count(*)::text FROM sct_push_private.outbox
 WHERE notification_id='$PENDING_ID'::uuid AND state='pending';
SELECT 'schema_versions=' || count(*)::text FROM supabase_migrations.schema_migrations;
SELECT 'has_v78=' || (count(*) FILTER (WHERE version='20261211023000'))::text
  FROM supabase_migrations.schema_migrations;
SQL
# Exact equality: catalog + ACLs + controls + outbox (not version count alone).
diff -u "$work/baseline_after_fixture.txt" "$work/after_fault.txt"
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
# Legitimate 78 install must change expand definitions vs pre-78 baseline.
post_one="$(psql_local -c "SELECT md5(pg_get_functiondef('sct_push_private.expand_one(uuid)'::regprocedure))")"
base_one="$(grep -F 'expand_one_def=' "$work/baseline_after_fixture.txt" | sed 's/^expand_one_def=//')"
test "$post_one" != "$base_one"
# Historical pending outbox preserved after successful gate install.
test "$(psql_local -c "SELECT count(*) FROM sct_push_private.outbox WHERE notification_id='$PENDING_ID'::uuid AND state='pending'")" = 1
test "$(psql_local -c "SELECT sct_push_private.expand_one('$PENDING_ID'::uuid)")" = 0
test "$(psql_local -c "SELECT state FROM sct_push_private.outbox WHERE notification_id='$PENDING_ID'::uuid")" = pending
echo 'PASS: Beta expand gate migration 78 applied with fail-closed expand path'
echo 'PASS: Beta expand gate P0001 rollback restored catalog controls and outbox baseline'
