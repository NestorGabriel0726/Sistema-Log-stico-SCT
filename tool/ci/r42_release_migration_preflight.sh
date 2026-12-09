#!/usr/bin/env bash
# Generate and exercise the release migration in a disposable GitHub runner.
# No hosted target, no git push, no secrets or raw advisor payload in logs.
set -Eeuo pipefail
umask 077
test "${GITHUB_ACTIONS:-}" = true
test "${GITHUB_REF:-}" = refs/heads/sct/android-web-windows
test "$(git rev-parse HEAD)" = "$GITHUB_SHA"
test "$(pwd -P)" = "$(cd "$GITHUB_WORKSPACE" && pwd -P)"
export PGHOST=127.0.0.1 PGPORT=54322 PGDATABASE=postgres PGUSER=postgres PGPASSWORD=postgres
work="$(mktemp -d "$RUNNER_TEMP/r42-migration.XXXXXX")"
trap 'rm -rf "$work"' EXIT
psql_local() { psql -XAtqw -v ON_ERROR_STOP=1 "$@"; }
test "$(psql_local -c 'SELECT count(*) FROM supabase_migrations.schema_migrations')" = 69
test "$(psql_local -c "SELECT (to_regnamespace('sct_financial_snapshot_private') IS NULL)::int")" = 1
# CLI 3.2.0 target-flags.ts declares --local as hidden, not removed.
# Keep explicit --local on every database command. The old grep of hidden
# flags was guaranteed to fail, despite the command supporting local mode.
cli_version="$(supabase --version)"
test "$cli_version" = 3.2.0 || { echo '::error::Unexpected Supabase CLI version'; exit 1; }
echo "R42_PREFLIGHT cli_version=$cli_version"
stage=cli_help
trap 'status=$?; printf "::error::R42 preflight failed stage=%s line=%s exit=%s (raw output withheld)\n" "$stage" "$LINENO" "$status" >&2; exit "$status"' ERR
supabase migration new --help > "$work/new-help"
supabase migration up --help > "$work/up-help"
supabase migration list --help > "$work/list-help"
supabase db advisors --help > "$work/advisors-help"
supabase --help > "$work/cli-help"
require_flag() {
  local file="$1" flag="$2"
  if ! grep -Fq -- "$flag" "$work/$file"; then
    printf '::error::Required visible CLI option absent: %s %s\n' "$file" "$flag" >&2
    return 1
  fi
}
# The visible selector in v3 is --remote; never pass it. --local is
# verified against the pinned source, and the loopback catalog checks
# before/after prove that migration application reaches the local stack.
for help in up-help list-help advisors-help; do
  require_flag "$help" --remote
done
for flag in --type --fail-on --level; do
  require_flag advisors-help "$flag"
done
require_flag cli-help --output-format
output=(--output-format json)
echo 'PASS: R4.2 pinned CLI visible flag contract; explicit hidden local selector retained'
advisors() {
  supabase db advisors --local --type security --level warn --fail-on none "${output[@]}" > "$work/$1.json" 2>"$work/$1.err" || {
    echo "::error::Local security advisor execution failed ($1; raw diagnostics withheld)"
    exit 1
  }
}
stage=advisors_before
advisors before
python3 tool/ci/r42_security_advisor_delta.py "$work/before.json" "$work/before.json"
echo 'PASS: R4.2 local advisor baseline parsed'
stage=migration_generate
shopt -s nullglob
old=(supabase/migrations/*_r42_financial_snapshot.sql)
test "${#old[@]}" = 0
supabase migration new r42_financial_snapshot
generated=(supabase/migrations/*_r42_financial_snapshot.sql)
test "${#generated[@]}" = 1
migration="${generated[0]}"
name="$(basename "$migration")"
[[ "$name" =~ ^[0-9]{14}_r42_financial_snapshot\.sql$ ]]
version="${name%%_*}"
[[ "$version" > 20261208171713 ]]
# Migration runner owns the outer transaction. Remove exactly the outer
# BEGIN/COMMIT, not any function-body BEGIN or the installation checks.
python3 - "$migration" <<'PY'
from pathlib import Path
import sys
source=Path('supabase/ci/r42_financial_snapshot_release.sql').read_text()
lines=source.splitlines(keepends=True)
assert lines.count('BEGIN;\n')==1 and lines[-1].strip()=='COMMIT;'
lines.remove('BEGIN;\n')
lines.pop()
Path(sys.argv[1]).write_text(''.join(lines))
PY
echo "R42_MIGRATION_GENERATED=$name"
echo "R42_MIGRATION_SHA256=$(sha256sum "$migration" | cut -d' ' -f1)"
# Upgrade the actual 69-migration baseline via the pinned CLI, not a psql
# install that bypasses migration history. All subsequent suites run on 70.
stage=migration_apply
supabase migration up --local > "$work/up.log" 2>&1 || {
  echo '::error::Disposable migration application failed (raw SQL withheld)'
  grep -Eo 'SQLSTATE [0-9A-Z]{5}|At statement: [0-9]+' "$work/up.log" | sort -u || true
  exit 1
}
stage=migration_catalog
supabase migration list --local
test "$(psql_local -c 'SELECT count(*) FROM supabase_migrations.schema_migrations')" = 70
test "$(psql_local -c "SELECT count(*) FROM supabase_migrations.schema_migrations WHERE version='$version'")" = 1
test "$(psql_local -c "SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='public' AND p.proname IN ('sct_financial_snapshot_open','sct_financial_snapshot_read','sct_financial_snapshot_close') AND NOT p.prosecdef")" = 3
echo 'PASS: R4.2 CLI-generated release migration applied and recorded over 69-migration baseline'
stage=advisors_after
advisors after
stage=advisors_compare
python3 tool/ci/r42_security_advisor_delta.py "$work/before.json" "$work/after.json"
echo 'PASS: R4.2 local security advisor comparison completed without new warning/error'
