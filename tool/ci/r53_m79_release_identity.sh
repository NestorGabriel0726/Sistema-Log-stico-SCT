#!/usr/bin/env bash
# Exact CI-generated release identity; never infer the version from a glob.
set -euo pipefail
umask 077
test "${GITHUB_ACTIONS:-}" = true
test "${GITHUB_REF:-}" = refs/heads/sct/r5-integrated
. "$(cd "$(dirname "$0")" && pwd -P)/sct_authorized_github_ref.sh"
cd "$(git rev-parse --show-toplevel)"
export PGHOST=127.0.0.1 PGPORT=54322 PGDATABASE=postgres PGUSER=postgres PGPASSWORD=postgres
unset PGSERVICE PGSERVICEFILE PGHOSTADDR SCT_LOCAL_PG_ADMIN_DSN SUPABASE_ACCESS_TOKEN
manifest=supabase/ci/r53_m79_release_identity.txt
test "$(wc -l < "$manifest")" = 1
read -r version digest trailing < "$manifest"
test -z "${trailing:-}"
[[ "$version" =~ ^[0-9]{14}$ && "$version" > 20261211023000 ]]
[[ "$digest" =~ ^[0-9a-f]{64}$ ]]
migration="supabase/migrations/${version}_r53_contextual_colo_seat_occupancy.sql"
parked="$RUNNER_TEMP/r53_m79_parked.sql"
check_bytes() {
  cmp -s supabase/ci/r53_contextual_colo_seat_occupancy_candidate.sql "$1"
  printf '%s  %s\n' "$digest" "$1" | sha256sum -c - >/dev/null
}
check_history() {
  python3 - "$1" <<'PY'
from pathlib import Path
import hashlib, sys
expected={}
for line in Path('supabase/ci/r53_m78_git_blobs.txt').read_text().splitlines():
    oid,path=line.split()
    assert path not in expected
    expected[path]=oid
assert len(expected)==78
extra=sys.argv[1]
actual={p.as_posix() for p in Path('supabase/migrations').glob('*.sql')}
assert actual == set(expected)|({extra} if extra else set())
for path,oid in expected.items():
    data=Path(path).read_bytes()
    assert hashlib.sha1(b'blob '+str(len(data)).encode()+b'\0'+data).hexdigest()==oid
PY
}
psql_local() { psql -XAtqw -v ON_ERROR_STOP=1 "$@"; }
case "${1:-}" in
  park)
    check_bytes "$migration"
    check_history "$migration"
    test ! -e "$parked"
    git ls-files --error-unmatch "$migration" >/dev/null
    mv -- "$migration" "$parked"
    check_history ""
    echo 'PASS: R53 preserved M78 historical gates with exact M79 parked'
    ;;
  restore)
    test ! -e "$migration"
    check_bytes "$parked"
    check_history ""
    mv -- "$parked" "$migration"
    check_bytes "$migration"
    check_history "$migration"
    ;;
  installed)
    check_bytes "$migration"
    check_history "$migration"
    test "$(psql_local -c 'SELECT count(*) FROM supabase_migrations.schema_migrations')" = 79
    test "$(psql_local -c "SELECT count(*) FROM supabase_migrations.schema_migrations WHERE version='$version'")" = 1
    test "$(psql_local -c "SELECT (NOT push_enqueue_enabled AND NOT device_register_enabled)::int FROM sct_push_private.beta_policy WHERE singleton")" = 1
    test "$(psql_local -c "SELECT public.passenger_occupies_seat('COLO','2021-07-11','2027-07-10',6)::int||':'||public.passenger_occupies_seat('COLO','2021-07-10','2027-07-10',6)::int||':'||public.passenger_occupies_seat('COLO','2020-07-09','2027-07-10',6)::int")" = '0:1:1'
    test "$(psql_local -c "SELECT (NOT has_function_privilege('authenticated','public.trg_r53_validate_colo_context()','EXECUTE') AND NOT has_function_privilege('anon','public.trg_r53_validate_colo_context()','EXECUTE') AND NOT has_function_privilege('service_role','public.trg_r53_validate_colo_context()','EXECUTE'))::int")" = 1
    echo "PASS: R53 checked-in M79 installed version=$version sha256=$digest"
    ;;
  path)
    check_bytes "$migration"
    check_history "$migration"
    printf '%s\n' "$migration"
    ;;
  *) exit 2 ;;
esac
