#!/usr/bin/env bash
# Prove the exact checked-in CLI-generated release, never a linked database.
set -euo pipefail
umask 077
test "$GITHUB_ACTIONS" = true
test "$GITHUB_REF" = refs/heads/sct/r5-integrated
. "$(cd "$(dirname "$0")" && pwd -P)/sct_authorized_github_ref.sh"
cd "$(git rev-parse --show-toplevel)"
test "$(git rev-parse HEAD)" = "$GITHUB_SHA"
export PGHOST=127.0.0.1 PGPORT=54322 PGDATABASE=postgres PGUSER=postgres PGPASSWORD=postgres
unset PGSERVICE PGSERVICEFILE PGHOSTADDR SCT_LOCAL_PG_ADMIN_DSN SUPABASE_ACCESS_TOKEN
mode="$1"
[[ "$mode" = database || "$mode" = realtime ]]
source=supabase/ci/r54_m81_receipt_gc_release.sql
work="$(mktemp -d "$RUNNER_TEMP/r54-m81.XXXXXX")"
generated=""
release=tool/ci/r54_m81_release_identity.sh
parked="$RUNNER_TEMP/r54_m81_parked.sql"
test -f "$parked"
phase=baseline
psql_local() { psql -XAtqw -v ON_ERROR_STOP=1 "$@"; }
count_migrations() { psql_local -c 'SELECT count(*) FROM supabase_migrations.schema_migrations'; }
history() {
python3 - "$1" <<'PY'
from pathlib import Path
import hashlib,sys
expected={}
for line in Path('supabase/ci/r53_m78_git_blobs.txt').read_text().splitlines():
    oid,path=line.split()
    assert path not in expected
    expected[path]=oid
assert len(expected)==78
for path,oid in expected.items():
    data=Path(path).read_bytes()
    assert hashlib.sha1(b'blob '+str(len(data)).encode()+b'\0'+data).hexdigest()==oid
for stage,m,suffix in [('r53','m79','r53_contextual_colo_seat_occupancy'),('r54','m80','r54_capture_generic_plan')]:
    version,digest=Path(f'supabase/ci/{stage}_{m}_release_identity.txt').read_text().split()
    p=Path(f'supabase/migrations/{version}_{suffix}.sql')
    assert hashlib.sha256(p.read_bytes()).hexdigest()==digest
    expected[p.as_posix()]=digest
assert len(expected)==80
extra=sys.argv[1]
actual={p.as_posix() for p in Path('supabase/migrations').glob('*.sql')}
assert actual==set(expected)|({extra} if extra else set())
PY
}
old_catalog() {
  psql_local -c "SELECT encode(sha256(convert_to(jsonb_build_array(
    (SELECT jsonb_agg(version ORDER BY version) FROM supabase_migrations.schema_migrations),
    (SELECT jsonb_agg(jsonb_build_array(policyname,permissive,roles,cmd,qual,with_check) ORDER BY policyname) FROM pg_policies WHERE schemaname='storage' AND tablename='objects'),
    (SELECT jsonb_agg(pg_get_triggerdef(oid) ORDER BY tgname) FROM pg_trigger WHERE NOT tgisinternal AND tgrelid IN ('storage.objects'::regclass,'public.payment_receipts'::regclass)),
    to_regnamespace('sct_receipt_gc_private') IS NULL,
    NOT EXISTS(SELECT 1 FROM pg_roles WHERE rolname='sct_receipt_gc_executor')
  )::text,'UTF8')),'hex')"
}
release_catalog() {
  psql_local -c "SELECT encode(sha256(convert_to(jsonb_build_array(
    (SELECT jsonb_agg(jsonb_build_array(p.oid::regprocedure::text,pg_get_functiondef(p.oid),p.proacl::text) ORDER BY p.oid::regprocedure::text) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='sct_receipt_gc_private'),
    (SELECT jsonb_agg(jsonb_build_array(table_name,column_name,ordinal_position,data_type,column_default,is_nullable) ORDER BY table_name,ordinal_position) FROM information_schema.columns WHERE table_schema='sct_receipt_gc_private'),
    (SELECT jsonb_agg(pg_get_constraintdef(c.oid) ORDER BY c.conname) FROM pg_constraint c JOIN pg_namespace n ON n.oid=c.connamespace WHERE n.nspname='sct_receipt_gc_private'),
    (SELECT jsonb_agg(jsonb_build_array(policyname,permissive,roles,cmd,qual,with_check) ORDER BY policyname) FROM pg_policies WHERE schemaname='storage' AND tablename='objects'),
    (SELECT jsonb_agg(pg_get_triggerdef(oid) ORDER BY tgname) FROM pg_trigger WHERE NOT tgisinternal AND tgrelid IN ('storage.objects'::regclass,'public.payment_receipts'::regclass))
  )::text,'UTF8')),'hex')"
}
history ""
bash tool/ci/r54_m80_release_identity.sh installed
baseline="$(old_catalog)"
cleanup() {
  local rc=$?
  trap - EXIT
  if ((rc!=0)); then
    printf 'R54_M81_FAILURE phase=%s exit=%s\n' "$phase" "$rc"
    for log in "$work"/*.log; do
      [[ -f "$log" ]] || continue
      grep -Eo 'R54_[A-Z0-9_]+|SQLSTATE [0-9A-Z]{5}|(ERROR|FATAL): +[0-9A-Z]{5}:' "$log" | sort -u || true
    done
  fi
  if [[ "$mode" = database || "$rc" != 0 ]]; then
    if [[ -n "$generated" && -f "$generated" ]]; then
      # Restore only the exact original reviewed bytes after fault injection.
      cp "$source" "$generated"
      bash "$release" park
    fi
    history ""
    # Realtime has a live disposable pg_cron job. Unschedule before reset
    # removes its extension; the outer EXIT trap becomes an idempotent no-op.
    if [[ "$mode" = realtime ]]; then
      bash tool/ci/r42_native_maintenance.sh stop
    fi
    supabase db reset --local --no-seed > "$work/restore.log" 2>&1
    bash tool/ci/r54_m80_release_identity.sh installed
    test "$(old_catalog)" = "$baseline"
    echo 'PASS: R54 M81 checked-in proof restored exact M80 history and baseline catalog'
    bash "$release" restore
    if ((rc==0)); then
      supabase migration up --local > "$work/final-install.log" 2>&1
      verify_installed
      test "$(release_catalog)" = "$incremental"
      echo 'PASS: R54 M81 exact checked-in release restored and installed after M80 proof'
    fi
  fi
  rm -rf "$work"
  exit "$rc"
}
trap cleanup EXIT
phase=cli
supabase --version
supabase migration new --help > "$work/new.help" 2>&1
supabase migration up --help > "$work/up.help" 2>&1
supabase db advisors --help > "$work/advisors.help" 2>&1
phase=advisors_before
supabase db advisors --local --type security --level warn --fail-on none --output-format json > "$work/before.json" 2>"$work/before.err"
phase=checked_in
read -r version digest < supabase/ci/r54_m81_release_identity.txt
generated="supabase/migrations/${version}_r54_receipt_gc.sql"
bash "$release" restore
test "$(bash "$release" path)" = "$generated"
# The lock, backfill, policies and triggers must share a single explicit
# transaction. Verify the unique outer boundaries before either mode applies it.
test "$(grep -c '^BEGIN;$' "$source")" = 1
test "$(grep -c '^COMMIT;$' "$source")" = 1
test "$(tail -n 1 "$source")" = 'COMMIT;'
test "$(grep -c '^LOCK TABLE public.payment_receipts, storage.objects IN SHARE ROW EXCLUSIVE MODE;$' "$source")" = 1
history "$generated"
cmp -s "$source" "$generated"
printf '%s  %s\n' "$digest" "$generated" | sha256sum -c - >/dev/null
printf 'R54_M81_CHECKED_IN mode=%s version=%s sha256=%s path=%s\n' "$mode" "$version" "$digest" "$generated"
verify_installed() {
  test "$(count_migrations)" = 81
  test "$(psql_local -c "SELECT count(*) FROM supabase_migrations.schema_migrations WHERE version='$version'")" = 1
  history "$generated"
  cmp -s "$source" "$generated"
  bash "$release" installed
  psql_local -f supabase/ci/r54_m81_installed_audit.sql
}
if [[ "$mode" = database ]]; then
  phase=rollback
  # Inject the fault INSIDE the explicit transaction, immediately before
  # COMMIT. Appending a fault after COMMIT would not prove rollback.
  python3 - "$source" "$generated" <<'PY'
from pathlib import Path
import sys
source, target = map(Path, sys.argv[1:])
data = source.read_bytes()
assert target.read_bytes() == data
commit = b'COMMIT;\n'
assert data.endswith(commit)
assert data.splitlines().count(b'BEGIN;') == 1
assert data.splitlines().count(b'COMMIT;') == 1
fault = b"DO $fault$ BEGIN RAISE EXCEPTION USING ERRCODE='P0001',MESSAGE='R54_M81_FORCED_ROLLBACK'; END $fault$;\n"
assert fault not in data
target.write_bytes(data[:-len(commit)] + fault + commit)
assert target.read_bytes() == data[:-len(commit)] + fault + commit
PY
  echo 'PASS: R54 M81 fault injected immediately before explicit COMMIT'
  if supabase migration up --local > "$work/fault.log" 2>&1; then exit 1; fi
  grep -Fq 'R54_M81_FORCED_ROLLBACK' "$work/fault.log"
  grep -Fq 'SQLSTATE P0001' "$work/fault.log"
  test "$(count_migrations)" = 80
  test "$(old_catalog)" = "$baseline"
  cp "$source" "$generated"
  cmp -s "$source" "$generated"
  history "$generated"
  printf '%s  %s\n' "$digest" "$generated" | sha256sum -c - >/dev/null
  echo 'PASS: R54 M81 CLI P0001 rollback exact M80 catalog and history'
fi
phase=incremental
supabase migration up --local > "$work/install.log" 2>&1
verify_installed
incremental="$(release_catalog)"
printf 'R54_M81_INCREMENTAL catalog=%s\n' "$incremental"
phase=advisors_after
supabase db advisors --local --type security --level warn --fail-on none --output-format json > "$work/after.json" 2>"$work/after.err"
python3 tool/ci/r42_security_advisor_delta.py "$work/before.json" "$work/after.json"
if [[ "$mode" = database ]]; then
  phase=reset
  supabase db reset --local --no-seed > "$work/reset.log" 2>&1
  verify_installed
  test "$(release_catalog)" = "$incremental"
  echo "PASS: R54 M81 clean reset exact incremental catalog sha256=$incremental"
else
  echo 'PASS: R54 M81 exact checked-in migration installed before actual SDK journey'
fi
phase=complete
