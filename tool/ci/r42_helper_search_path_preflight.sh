#!/usr/bin/env bash
# Disposable advisor hardening only; no hosted target.
set -euo pipefail
umask 077
test "${GITHUB_ACTIONS:-}" = true
# Exact two-branch allowlist; identity control retained, no wildcards.
. "$(cd "$(dirname "$0")" && pwd -P)/sct_authorized_github_ref.sh"
test "$(git rev-parse HEAD)" = "$GITHUB_SHA"
export PGHOST=127.0.0.1 PGPORT=54322 PGDATABASE=postgres PGUSER=postgres PGPASSWORD=postgres
psql_local() { psql -XAtqw -v ON_ERROR_STOP=1 "$@"; }
test "$(psql_local -c 'SELECT count(*) FROM supabase_migrations.schema_migrations')" = 71
work="$(mktemp -d "$RUNNER_TEMP/r42-search-path.XXXXXX")"
trap 'rm -rf "$work"' EXIT
# All pg_proc attributes except proconfig must be byte-for-byte unchanged.
catalog() {
  psql_local -c "SELECT (to_jsonb(p)-'proconfig')::text FROM pg_catalog.pg_proc p WHERE p.oid IN ('public.calculate_age_on_date(date,date)'::regprocedure,'public.is_authenticated_user()'::regprocedure,'public.normalize_text(text)'::regprocedure,'public.trigger_normalize_people_name()'::regprocedure) ORDER BY p.oid"
}
catalog > "$work/catalog.before"
test "$(wc -l < "$work/catalog.before")" = 4
supabase db advisors --local --type security --level warn --fail-on none --output-format json > "$work/before.json" 2>"$work/before.err"
migration="supabase/migrations/20261209212729_r42_fixed_helper_search_path.sql"
git ls-files --error-unmatch "$migration" >/dev/null
printf '%s  %s\n' '19cb1f012131f33c4f35208336a52d6ccdbf662951022a46ec213b89fab5f67f' "$migration" | sha256sum -c -
cmp -s supabase/ci/r42_search_path_candidate.sql "$migration"
supabase migration up --local > "$work/install.log" 2>&1 || {
  echo '::error::Search path migration application failed (raw SQL withheld)'
  grep -Eo 'SQLSTATE [0-9A-Z]{5}|At statement: [0-9]+' "$work/install.log" | sort -u || true
  exit 1
}
supabase migration list --local
test "$(psql_local -c 'SELECT count(*) FROM supabase_migrations.schema_migrations')" = 72
test "$(psql_local -c "SELECT count(*) FROM supabase_migrations.schema_migrations WHERE version='20261209212729'")" = 1
echo 'PASS: R4.2-C2L checked-in helper migration upgrade 71 to 72 exact identity'
catalog > "$work/catalog.after"
cmp -s "$work/catalog.before" "$work/catalog.after"
echo 'PASS: R4.2-C2K function bodies ACL ownership volatility and all non-config catalog attributes unchanged'
psql_local -v VERBOSITY=verbose -f supabase/ci/r42_search_path_probe.sql > "$work/probe.log" 2>&1 || {
  echo '::error::Search path regression failed (raw output withheld)'
  grep -Eo 'R42_[A-Z_]+|(?:ERROR|FATAL): +[0-9A-Z]{5}:' "$work/probe.log" | sort -u || true
  exit 1
}
grep -Fx 'PASS: R4.2-C2K fixed search path age boundary null normalization identity and trigger shadow resistance' "$work/probe.log"
supabase db advisors --local --type security --level warn --fail-on none --output-format json > "$work/after.json" 2>"$work/after.err"
python3 tool/ci/r42_security_advisor_delta.py "$work/before.json" "$work/after.json"
python3 - "$work/before.json" "$work/after.json" <<'PY'
import sys
sys.path.insert(0,'tool/ci')
from r42_security_advisor_delta import load
before,after=map(load,sys.argv[1:])
expected={'calculate_age_on_date','is_authenticated_user','normalize_text','trigger_normalize_people_name'}
assert sum(before.values())==4
assert {obj for (name,level,_,schema,obj,_),count in before.items() if name=='function_search_path_mutable' and level=='WARN' and schema=='public' and count==1}==expected
assert not after
print('PASS: R4.2-C2K all four preexisting security warnings removed; zero WARN/ERROR')
PY
echo 'PASS: R4.2-C2L migration 72 preserved helper behavior and zero local security warnings'
