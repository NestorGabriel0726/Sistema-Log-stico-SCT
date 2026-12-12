#!/usr/bin/env bash
# Verify release after clean reset or incremental upgrade; no DDL.
set -euo pipefail
umask 077
test "${GITHUB_ACTIONS:-}" = true
# Exact three-branch allowlist; identity control retained, no wildcards.
. "$(cd "$(dirname "$0")" && pwd -P)/sct_authorized_github_ref.sh"
export PGHOST=127.0.0.1 PGPORT=54322 PGDATABASE=postgres PGUSER=postgres PGPASSWORD=postgres
migration="supabase/migrations/20261210161937_r44b2_financial_capture.sql"
nestloop="supabase/migrations/20261211001500_r44b2_capture_nestloop.sql"
ppidx="supabase/migrations/20261211004500_r44b2_passage_passengers_passage_idx.sql"
betapush="supabase/migrations/20261211013000_beta_inapp_push_suspend.sql"
betaopen="supabase/migrations/20261211020000_beta_inapp_open_context_block.sql"
betaexpand="supabase/migrations/20261211023000_beta_inapp_expand_gate.sql"
source="supabase/ci/r44b2_capture_release.sql"
version="20261210161937"
nest_version="20261211001500"
idx_version="20261211004500"
beta_version="20261211013000"
open_version="20261211020000"
expand_version="20261211023000"
cmp -s "$source" "$migration"
printf '%s  %s\n' '0d96f0db07b877f2603750d2e5b9209cd68a676f624c163773d81360598e71b9' "$migration" | sha256sum -c -
printf '%s  %s\n' '27b54327aee86dc8cddec94cb87b4f942876c24c1c7ba2a699713e596257f243' "$nestloop" | sha256sum -c -
printf '%s  %s\n' '26c1daf206fc777e4d5379e745bd1b69b87db1caafae147c1027c4ca5f64bd78' "$ppidx" | sha256sum -c -
printf '%s  %s\n' '4818a450291af0e44277e49ec7a324fecc61a99c5e0798a09b484e8ab07af1ee' "$betapush" | sha256sum -c -
printf '%s  %s\n' '408ae6b73dfbc71f260345ce5fc8eac99288792a2f3abd8807b1b310cc2bba90' "$betaopen" | sha256sum -c -
printf '%s  %s\n' 'c41681d056f1eabb5b68d4f320980b412bff7690e7654003128ffeea27773ae2' "$betaexpand" | sha256sum -c -
psql_local() { psql -XAtqw -v ON_ERROR_STOP=1 "$@"; }
if [ "$GITHUB_REF" = "refs/heads/sct/r5-integrated" ] && [[ "$(psql_local -c 'SELECT count(*) FROM supabase_migrations.schema_migrations')" = 79 ]]; then
  bash tool/ci/r53_m79_release_identity.sh installed
else
  test "$(psql_local -c 'SELECT count(*) FROM supabase_migrations.schema_migrations')" = 78
fi
test "$(psql_local -c "SELECT count(*) FROM supabase_migrations.schema_migrations WHERE version='$version'")" = 1
test "$(psql_local -c "SELECT count(*) FROM supabase_migrations.schema_migrations WHERE version='$nest_version'")" = 1
test "$(psql_local -c "SELECT count(*) FROM supabase_migrations.schema_migrations WHERE version='$idx_version'")" = 1
test "$(psql_local -c "SELECT count(*) FROM supabase_migrations.schema_migrations WHERE version='$beta_version'")" = 1
test "$(psql_local -c "SELECT count(*) FROM supabase_migrations.schema_migrations WHERE version='$open_version'")" = 1
test "$(psql_local -c "SELECT count(*) FROM supabase_migrations.schema_migrations WHERE version='$expand_version'")" = 1
test "$(psql_local -c "SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='public' AND c.relname='idx_passage_passengers_passage' AND c.relkind='i'")" = 1
test "$(psql_local -c "SELECT (NOT push_enqueue_enabled AND NOT device_register_enabled)::int FROM sct_push_private.beta_policy WHERE singleton")" = 1
expected="$(python3 - "$migration" "$nestloop" <<'PY'
from pathlib import Path
import sys, hashlib
s=Path(sys.argv[1]).read_text()
n=Path(sys.argv[2]).read_text()
original=s.split('$original$')[1]
pay=s.split('$pay$')
alloc=s.split('$alloc$')
assert len(pay)==5 and len(alloc)==5
assert original.count(pay[1])==1 and original.count(alloc[1])==1
body=original.replace(pay[1],pay[3]).replace(alloc[1],alloc[3])
for tag in ('roots','links','passengers','days'):
  old=n.split(f'$old_{tag}$')[1]
  new=n.split(f'$new_{tag}$')[1]
  assert body.count(old)==1, tag
  body=body.replace(old,new)
assert body.count('CROSS JOIN LATERAL')==6
print(hashlib.sha256(body.encode('utf-8')).hexdigest())
PY
)"
actual="$(psql_local -c "SELECT encode(sha256(convert_to(p.prosrc,'UTF8')),'hex') FROM pg_proc p JOIN pg_roles r ON r.oid=p.proowner WHERE p.oid='sct_financial_snapshot_private.open_snapshot(uuid,uuid,uuid)'::regprocedure AND p.prosecdef AND p.proconfig=ARRAY['search_path=\"\"']::text[] AND r.rolname='sct_financial_snapshot_executor' AND NOT r.rolcanlogin AND NOT r.rolsuper AND NOT r.rolbypassrls AND NOT has_schema_privilege(r.oid,'sct_financial_snapshot_private','CREATE')")"
test "$actual" = "$expected"
work="$(mktemp -d "$RUNNER_TEMP/r44-verify.XXXXXX")"
trap 'rm -rf "$work"' EXIT
supabase db advisors --local --type security --level warn --fail-on none --output-format json > "$work/advisor.json" 2>"$work/advisor.err"
python3 - "$work/advisor.json" <<'PY'
import sys
sys.path.insert(0,'tool/ci')
from r42_security_advisor_delta import load
assert not load(sys.argv[1])
PY
echo 'PASS: R4.4B2c nest-loop capture body and passage_passengers(passage_id) index verified'
