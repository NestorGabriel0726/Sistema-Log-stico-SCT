#!/usr/bin/env bash
# Independent fail-closed verification for Beta disposable Push windows.
# Intended to be invoked from a separate process after EXIT trap / finally.
set -euo pipefail
umask 077
export PGHOST="${PGHOST:-127.0.0.1}" PGPORT="${PGPORT:-54322}" \
  PGDATABASE="${PGDATABASE:-postgres}" PGUSER="${PGUSER:-postgres}" \
  PGPASSWORD="${PGPASSWORD:-postgres}"
psql_local() { psql -XAtqw -v ON_ERROR_STOP=1 "$@"; }
test "$(psql_local -c "SELECT (NOT push_enqueue_enabled AND NOT device_register_enabled)::int FROM sct_push_private.beta_policy WHERE singleton")" = 1
test "$(psql_local -c 'SELECT circuit_open::int FROM sct_push_private.worker_control WHERE singleton')" = 1
test "$(psql_local -c 'SELECT (run_id IS NULL AND run_until IS NULL)::int FROM sct_push_private.worker_control WHERE singleton')" = 1
test "$(psql_local -c 'SELECT count(*) FROM sct_fid_private.allowlist')" = 0
test "$(psql_local -c 'SELECT (NOT enabled)::int FROM sct_fid_private.control WHERE singleton')" = 1
test "$(psql_local -c 'SELECT (sct_push_private.worker_acquire() IS NULL)::int')" = 1
test "$(psql_local -c 'SELECT count(*) FROM sct_device_private.active_bindings')" = 0
# Public wrappers must remain fail-closed for a synthetic authenticated identity.
psql_local <<'SQL' >/dev/null
DO $v$
DECLARE
  uid uuid := 'e3769000-0000-4000-8000-000000000001';
  cong uuid := 'e3769000-0000-4000-8000-000000000002';
  sid uuid := 'e3769000-0000-4000-8000-000000000003';
BEGIN
  INSERT INTO auth.users(id,email) VALUES (uid,'beta-verify@example.test')
    ON CONFLICT (id) DO NOTHING;
  INSERT INTO public.profiles(id,email,full_name)
    SELECT id,email,email FROM auth.users WHERE id=uid
    ON CONFLICT (id) DO NOTHING;
  INSERT INTO public.congregations(id,name,city,state)
    VALUES (cong,'Beta Verify','Salvador','BA')
    ON CONFLICT (id) DO NOTHING;
  INSERT INTO public.congregation_members(congregation_id,user_id,role,status)
    SELECT cong,uid,'ADMIN','ACTIVE'
    WHERE NOT EXISTS (
      SELECT 1 FROM public.congregation_members
      WHERE congregation_id=cong AND user_id=uid);
  INSERT INTO auth.sessions(id,user_id,created_at,updated_at)
    VALUES (sid,uid,now(),now())
    ON CONFLICT (id) DO NOTHING;
END
$v$;
SQL
# Reject open + register under fail-closed (authenticated JWT).
out="$(psql -XAtqw -v ON_ERROR_STOP=0 <<'SQL' || true
BEGIN;
SET LOCAL ROLE authenticated;
SET LOCAL request.jwt.claim.sub='e3769000-0000-4000-8000-000000000001';
SET LOCAL request.jwt.claims='{"sub":"e3769000-0000-4000-8000-000000000001","role":"authenticated","session_id":"e3769000-0000-4000-8000-000000000003"}';
SELECT public.open_notification_device_context('e3769000-0000-4000-8000-000000000002');
ROLLBACK;
SQL
)"
printf '%s\n' "$out" | grep -Fq 'PUSH_DISABLED'
out="$(psql -XAtqw -v ON_ERROR_STOP=0 <<'SQL' || true
BEGIN;
SET LOCAL ROLE authenticated;
SET LOCAL request.jwt.claim.sub='e3769000-0000-4000-8000-000000000001';
SET LOCAL request.jwt.claims='{"sub":"e3769000-0000-4000-8000-000000000001","role":"authenticated","session_id":"e3769000-0000-4000-8000-000000000003"}';
SELECT public.register_notification_device('e3769000-0000-4000-8000-000000000002',1,0,'ANDROID','beta-verify-token-xxxx');
ROLLBACK;
SQL
)"
printf '%s\n' "$out" | grep -Fq 'PUSH_DISABLED'
echo 'PASS: Beta fail-closed independently verified'
