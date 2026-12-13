#!/usr/bin/env bash
# R5.3-C1: read-only inventory against the actual installed M78 catalog.
# No hosted endpoint, no credentials outside the disposable runner.
set -euo pipefail
test "${GITHUB_ACTIONS:-}" = true
test "${GITHUB_REF:-}" = refs/heads/sct/r5-integrated
. "$(cd "$(dirname "$0")" && pwd -P)/sct_authorized_github_ref.sh"
export PGHOST=127.0.0.1 PGPORT=54322 PGDATABASE=postgres PGUSER=postgres PGPASSWORD=postgres
unset PGSERVICE PGSERVICEFILE PGHOSTADDR
export PGOPTIONS='-c default_transaction_read_only=on'
cd "$(git rev-parse --show-toplevel)"
# Hash every historical file, not just the six release migrations.
python3 - <<'PY'
from pathlib import Path
import hashlib
import re
import subprocess

manifest = Path('supabase/ci/r53_m78_git_blobs.txt')
expected = {}
for line in manifest.read_text().splitlines():
    oid, path = line.split('  ', 1)
    assert re.fullmatch(r'[0-9a-f]{40}', oid)
    assert re.fullmatch(r'supabase/migrations/\d+_[^/]+\.sql', path)
    assert path not in expected
    expected[path] = oid
actual = {p.as_posix() for p in Path('supabase/migrations').glob('*.sql')}
assert len(expected) == 78 and actual == set(expected), 'M78 chain mismatch'
for path, oid in expected.items():
    data = Path(path).read_bytes()
    blob = b'blob ' + str(len(data)).encode('ascii') + b'\0' + data
    assert hashlib.sha1(blob).hexdigest() == oid, 'historical migration changed: ' + path
print('PASS: R5.3-C1 all 78 baseline migration blobs byte-exact')

# Enumerate all tracked source files on this ref, not default-branch search.
# Print only paths, line numbers and fixed labels; no source bodies.
patterns = {
    'seat': re.compile(r'occupiesSeat|occupies_seat|occupiedSeats|occupied_seats|countSeatOccupancy|active_allocations_count|available_seats|COLO_CANNOT_OCCUPY_SEAT|ACTIVE_ALLOCATION_SEAT_CATEGORY_CHANGE', re.I),
    'family': re.compile(r'PassengerCategory\.colo|\bCOLO\b|responsiblePassengerId|responsible_passenger_id', re.I),
    'fare': re.compile(r'isPayingPassenger|isPayingForEvent|is_paying_passenger|qualifiesForColoFareExemption|minimumPayingAge|minimum_paying_age', re.I),
    'capacity': re.compile(r'CAPACITY_LESS_THAN_OCCUPANCY|VEHICLE_FULL|_capacitySeatBlock|vehicle_daily_capacity_summary|localCapacity|local_capacity', re.I),
}
paths = subprocess.check_output(['git','ls-files','-z']).decode().split('\0')
counts = dict.fromkeys(patterns,0)
scanned = 0
for name in sorted(set(paths)):
    if not name.startswith(('lib/','test/','integration_test/','tool/ci/','supabase/','scripts/','.github/workflows/')):
        continue
    if Path(name).suffix not in {'.dart','.sql','.sh','.py','.mjs','.js','.ts','.yml','.yaml','.inc','.ps1'}:
        continue
    scanned += 1
    path = Path(name)
    if not path.is_file():
        # Only explicitly pinned successor migrations may be parked while
        # reproducing M78. Still inventory their exact bytes, never skip them.
        allowed = {}
        for release, suffix in (
            ('m79','r53_contextual_colo_seat_occupancy'),
            ('m80','r54_capture_generic_plan'),
            ('m81','r54_receipt_gc'),
            ('m82','r54_financial_identity_sets'),
            ('m83','r54_legacy_summary_lateral'),
        ):
            stage = 'r53' if release == 'm79' else 'r54'
            version,digest = Path(f'supabase/ci/{stage}_{release}_release_identity.txt').read_text().split()
            assert re.fullmatch(r'[0-9]{14}',version)
            assert re.fullmatch(r'[0-9a-f]{64}',digest)
            allowed[f'supabase/migrations/{version}_{suffix}.sql'] = (
                Path(__import__('os').environ['RUNNER_TEMP'])/f'{stage}_{release}_parked.sql',digest)
        assert name in allowed, 'unexpected missing tracked source: ' + name
        parked,digest = allowed[name]
        data = parked.read_bytes()
        assert hashlib.sha256(data).hexdigest() == digest, 'parked successor hash mismatch: ' + name
        lines = data.decode('utf-8').splitlines()
        print(f'PASS: R53 source inventory exact parked successor {name}')
    else:
        lines = path.read_text(encoding='utf-8').splitlines()
    for label, pattern in patterns.items():
        nums = [str(i) for i, line in enumerate(lines,1) if pattern.search(line)]
        if nums:
            counts[label] += len(nums)
            print(f'R53_SOURCE {label} {name} lines={",".join(nums)}')
assert scanned >= 183 and all(counts.values()), 'source inventory incomplete'
print(f'PASS: R5.3-C1 tracked source inventory files={scanned} ' +
      ' '.join(f'{k}={v}' for k,v in counts.items()))
PY
psql -XAtqw -v ON_ERROR_STOP=1 <<'SQL'
BEGIN READ ONLY;
DO $audit$
BEGIN
  IF (SELECT count(*) FROM supabase_migrations.schema_migrations) <> 78 THEN
    RAISE EXCEPTION 'R53_EXPECTED_M78';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM sct_push_private.beta_policy WHERE singleton
      AND NOT push_enqueue_enabled AND NOT device_register_enabled
  ) THEN RAISE EXCEPTION 'R53_EXPECTED_PUSH_OFF'; END IF;
  IF public.passenger_occupies_seat('COLO'::public.passenger_category)
    IS DISTINCT FROM false THEN RAISE EXCEPTION 'R53_EXPECTED_LEGACY_SEAT_CONTRACT'; END IF;
  IF public.is_paying_passenger('COLO'::public.passenger_category,
      DATE '2021-07-10', DATE '2027-07-10', 6) IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'R53_EXPECTED_CONTEXTUAL_FARE'; END IF;
END
$audit$;
-- Inspect installed routines, including renamed internal implementations.
-- Source-body matches are a conservative lexical inventory, not a proof
-- of semantic reachability. Never print bodies, ACL secrets or row data.
WITH routines AS (
  SELECT p.oid, n.nspname, p.proname,
    pg_get_function_identity_arguments(p.oid) AS args,
    p.prosrc AS body, p.prosecdef, p.proconfig, r.rolname AS owner,
    encode(sha256(convert_to(p.prosrc,'UTF8')),'hex') AS body_hash
  FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
  JOIN pg_roles r ON r.oid=p.proowner
  WHERE p.prokind IN ('f','p') AND
    (n.nspname='public' OR n.nspname LIKE 'sct\_%' ESCAPE '\')
),
classified AS (
  SELECT *, concat_ws(',',
    CASE WHEN body ~* 'passenger_occupies_seat|COLO_CANNOT_OCCUPY_SEAT|ACTIVE_ALLOCATION_SEAT_CATEGORY_CHANGE' OR proname='passenger_occupies_seat' THEN 'seat' END,
    CASE WHEN body ~* 'COLO|responsible_passenger_id' THEN 'family' END,
    CASE WHEN body ~* 'is_paying_passenger|minimum_paying_age' THEN 'fare' END,
    CASE WHEN body ~* 'VEHICLE_FULL|CAPACITY_LESS_THAN_OCCUPANCY|local_capacity|vehicle_daily_capacity_summary' THEN 'capacity' END,
    CASE WHEN body ~* 'allocate_passenger|relocate_passenger|substitute_allocated_passenger|_lock_complete_travel_group|_check_passage_finance' THEN 'caller' END
  ) AS tags
  FROM routines
)
SELECT 'R53_CATALOG_ROUTINE ' || jsonb_build_object(
  'schema',nspname,'name',proname,'args',args,'tags',tags,'definer',prosecdef,
  'owner',owner,'search_path',proconfig,'body_sha256',body_hash)::text
FROM classified WHERE tags<>'' ORDER BY nspname,proname,args;

WITH definitions AS (
  SELECT c.oid,n.nspname,c.relname,c.relkind,c.reloptions,
    pg_get_viewdef(c.oid,true) AS body
  FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
  WHERE c.relkind IN ('v','m') AND
    (n.nspname='public' OR n.nspname LIKE 'sct\_%' ESCAPE '\')
)
SELECT 'R53_CATALOG_VIEW ' || jsonb_build_object(
  'schema',nspname,'name',relname,'kind',relkind,'options',reloptions,
  'body_sha256',encode(sha256(convert_to(body,'UTF8')),'hex'))::text
FROM definitions WHERE body ~* 'passenger_occupies_seat|COLO|responsible_passenger_id|is_paying_passenger|minimum_paying_age|local_capacity|available_seats|vehicle_daily_capacity_summary'
ORDER BY nspname,relname;

SELECT 'R53_CATALOG_TRIGGER ' || jsonb_build_object(
  'table',n.nspname||'.'||c.relname,'name',t.tgname,'enabled',t.tgenabled,
  'function',p.proname,'args',pg_get_function_identity_arguments(p.oid),
  'definition_sha256',encode(sha256(convert_to(pg_get_triggerdef(t.oid),'UTF8')),'hex'))::text
FROM pg_trigger t JOIN pg_class c ON c.oid=t.tgrelid
JOIN pg_namespace n ON n.oid=c.relnamespace JOIN pg_proc p ON p.oid=t.tgfoid
WHERE NOT t.tgisinternal AND n.nspname='public' AND c.relname IN
  ('events','event_passengers','passenger_days','passenger_allocations','vehicles','passages','passage_passengers')
ORDER BY c.relname,t.tgname;

-- Actual catalog dependency edges where PostgreSQL tracks them (e.g. views).
-- PL/pgSQL call bodies also require the lexical inventory above.
SELECT DISTINCT 'R53_CATALOG_SEAT_DEP ' || jsonb_build_object(
  'dependent_class',d.classid::regclass::text,
  'dependent',pg_describe_object(d.classid,d.objid,d.objsubid),
  'type',d.deptype)::text
FROM pg_depend d
WHERE d.refclassid='pg_proc'::regclass AND
  d.refobjid='public.passenger_occupies_seat(public.passenger_category)'::regprocedure
ORDER BY 1;

SELECT 'R53_CATALOG_BASELINE paid_colo_server=0 migrations=78 push=off';
ROLLBACK;
SQL
echo 'PASS: R5.3-C1 actual M78 catalog read-only inventory verified'
