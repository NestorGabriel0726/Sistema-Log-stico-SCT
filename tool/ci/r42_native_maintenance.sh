#!/usr/bin/env bash
# Disposable native cron acceptance harness. No hosted target, no scheduler
# migration, no service credential, no HTTP. Use the existing owner-only purge.
set -euo pipefail
umask 077
test "${GITHUB_ACTIONS:-}" = true
# Exact three-branch allowlist; identity control retained, no wildcards.
. "$(cd "$(dirname "$0")" && pwd -P)/sct_authorized_github_ref.sh"
test "$(git rev-parse HEAD)" = "$GITHUB_SHA"
export PGHOST=127.0.0.1 PGPORT=54322 PGDATABASE=postgres PGUSER=postgres PGPASSWORD=postgres
psql_local() { psql -XAtqw -v ON_ERROR_STOP=1 "$@"; }
job=sct-r42-disposable-purge
idfile="$RUNNER_TEMP/r42-cron-job-id"
case "${1:-}" in
  start)
    test ! -e "$idfile"
    test "$(psql_local -c "SELECT (current_user='postgres' AND current_database()='postgres')::int")" = 1
    if test -n "${SCT_R44_RELEASE_MIGRATION:-}"; then
      [[ "$SCT_R44_RELEASE_MIGRATION" =~ ^[0-9]{14}$ ]]
      [[ "$SCT_R44_RELEASE_MIGRATION" > 20261209212729 ]]
      if [ "$GITHUB_REF" = "refs/heads/sct/r5-integrated" ]; then
        bash tool/ci/r53_m79_release_identity.sh installed
      else
        test "$(psql_local -c "SELECT count(*) FROM supabase_migrations.schema_migrations")" = 78
      fi
      test "$(psql_local -c "SELECT count(*) FROM supabase_migrations.schema_migrations WHERE version='$SCT_R44_RELEASE_MIGRATION'")" = 1
      test "$(psql_local -c "SELECT count(*) FROM supabase_migrations.schema_migrations WHERE version='20261211001500'")" = 1
      test "$(psql_local -c "SELECT count(*) FROM supabase_migrations.schema_migrations WHERE version='20261211004500'")" = 1
      test "$(psql_local -c "SELECT count(*) FROM supabase_migrations.schema_migrations WHERE version='20261211013000'")" = 1
      test "$(psql_local -c "SELECT count(*) FROM supabase_migrations.schema_migrations WHERE version='20261211020000'")" = 1
      test "$(psql_local -c "SELECT count(*) FROM supabase_migrations.schema_migrations WHERE version='20261211023000'")" = 1
      test "$(psql_local -c "SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='public' AND c.relname='idx_passage_passengers_passage' AND c.relkind='i'")" = 1
    else
      test "$(psql_local -c "SELECT count(*) FROM supabase_migrations.schema_migrations")" = 72
    fi
    test "$(psql_local -c "SELECT count(*) FROM supabase_migrations.schema_migrations WHERE version='20261209212729'")" = 1
    test "$(psql_local -c "SELECT count(*) FROM supabase_migrations.schema_migrations WHERE version='20261209202749'")" = 1
    test "$(psql_local -c "SELECT count(*) FROM sct_financial_snapshot_private.capacity_slots")" = 8
    # Official installation schema; require actual runtime support, never
    # change preload configuration or restart the database to pass.
    psql_local -c 'CREATE EXTENSION IF NOT EXISTS pg_cron WITH SCHEMA pg_catalog' >/dev/null
    test "$(psql_local -c "SELECT (current_setting('cron.database_name')='postgres' AND current_setting('cron.log_run')='on')::int")" = 1
    test "$(psql_local -c "SELECT count(*) FROM cron.job WHERE jobname='$job'")" = 0
    id="$(psql_local -c "SELECT cron.schedule('$job','2 seconds','SELECT sct_financial_snapshot_private.purge_stale()')")"
    [[ "$id" =~ ^[0-9]+$ ]]
    printf '%s\n' "$id" > "$idfile"
    test "$(psql_local -c "SELECT count(*) FROM cron.job WHERE jobid=$id AND jobname='$job' AND username='postgres' AND database='postgres' AND active AND schedule='2 seconds' AND command='SELECT sct_financial_snapshot_private.purge_stale()'")" = 1
    # Do not start SDK tests until the scheduler has really executed.
    for n in $(seq 1 15); do
      if test "$(psql_local -c "SELECT count(*) FROM cron.job_run_details WHERE jobid=$id AND status='succeeded'")" -gt 0; then
        echo 'PASS: R4.2-C2I native disposable scheduler executed owner-only purge'
        exit 0
      fi
      test "$(psql_local -c "SELECT count(*) FROM cron.job_run_details WHERE jobid=$id AND status='failed'")" = 0
      sleep 1
    done
    echo '::error::Native scheduler did not execute within readiness budget'
    exit 1
    ;;
  verify)
    id="$(cat "$idfile")"
    [[ "$id" =~ ^[0-9]+$ ]]
    # Only aggregate status; never emit command text or return messages.
    counts="$(psql_local -c "SELECT count(*) FILTER (WHERE status='succeeded')||':'||count(*) FILTER (WHERE status='failed') FROM cron.job_run_details WHERE jobid=$id")"
    [[ "$counts" =~ ^[0-9]+:0$ ]]
    test "${counts%:*}" -ge 2
    test "$(psql_local -c "SELECT count(*) FROM cron.job WHERE jobid=$id AND jobname='$job' AND active")" = 1
    echo "R42_CRON succeeded:failed=$counts"
    echo 'PASS: R4.2-C2I native scheduler completed repeated maintenance without failed runs'
    # Only synthetic fixture insertion uses the pre-existing native local admin.
    # The SQL switches to postgres for scheduling, both retention deletes and checks.
    mapfile -t dbs < <(docker ps --format '{{.Names}}' | grep '^supabase_db_')
    test "${#dbs[@]}" = 1
    test -s supabase/ci/r42_cron_retention_candidate.sql
    awk -v candidate=supabase/ci/r42_cron_retention_candidate.sql \
      '/^\\ir r42_cron_retention_candidate[.]sql$/ { while ((rc=getline line < candidate) > 0) print line; if (rc<0) exit 1; close(candidate); n++; next } { print } END { if (n!=2) exit 1 }' \
      supabase/ci/r42_cron_retention_probe.sql | \
      docker exec -i "${dbs[0]}" psql -XAtqw -h /var/run/postgresql -U supabase_admin -d postgres -v ON_ERROR_STOP=1 -v VERBOSITY=verbose -f - > "$RUNNER_TEMP/r42-retention-probe.log" 2>&1 || {
      echo '::error::Cron retention regression failed (raw output withheld)'
      grep -Eo 'R42_RETENTION_[A-Z_]+|(ERROR|FATAL): +[0-9A-Z]{5}:' "$RUNNER_TEMP/r42-retention-probe.log" | sort -u || true
      exit 1
    }
    grep -Fx 'PASS: R4.2-C2M bounded 2000-run retention terminal-only exact job scope protected history and rollback' "$RUNNER_TEMP/r42-retention-probe.log"
    rm -f "$RUNNER_TEMP/r42-retention-probe.log"
    ;;
  verify-release)
    id="$(cat "$idfile")"
    [[ "$id" =~ ^[0-9]+$ ]]
    test "$(psql_local -c "SELECT count(*) FROM cron.job WHERE jobid=$id AND jobname='$job' AND active")" = 1
    mapfile -t dbs < <(docker ps --format '{{.Names}}' | grep '^supabase_db_')
    test "${#dbs[@]}" = 1
    # Exact versioned operational SQL: separately prove both reserved names,
    # and prove the still-running disposable job is excluded. No hosted action.
    test -s supabase/ops/r42_financial_history_retention.sql
    awk -v candidate=supabase/ops/r42_financial_history_retention.sql \
      '/^\\ir r42_financial_history_retention[.]sql$/ { while ((rc=getline line < candidate) > 0) print line; if (rc<0) exit 1; close(candidate); n++; next } { print } END { if (n!=2) exit 1 }' \
      supabase/ci/r42_cron_retention_release_probe.sql > "$RUNNER_TEMP/r42-retention-release-expanded.sql"
    if grep -Fq '\ir ' "$RUNNER_TEMP/r42-retention-release-expanded.sql"; then
      echo '::error::Unexpanded versioned retention include'
      exit 1
    fi
    echo 'PASS: R4.2-C2N exact SQL includes expanded twice before execution'
    docker exec -i "${dbs[0]}" psql -XAtqw -h /var/run/postgresql -U supabase_admin -d postgres -v ON_ERROR_STOP=1 -v VERBOSITY=verbose -f - < "$RUNNER_TEMP/r42-retention-release-expanded.sql" > "$RUNNER_TEMP/r42-retention-release.log" 2>&1 || {
      echo '::error::Versioned retention regression failed (raw output withheld)'
      grep -Eo 'R42_RETENTION_[A-Z_]+|(ERROR|FATAL): +[0-9A-Z]{5}:' "$RUNNER_TEMP/r42-retention-release.log" | sort -u || true
      exit 1
    }
    grep -Fx 'PASS: R4.2-C2N exact versioned operational retention both reserved jobs disposable exclusion protected history and rollback' "$RUNNER_TEMP/r42-retention-release.log"
    rm -f "$RUNNER_TEMP/r42-retention-release.log" "$RUNNER_TEMP/r42-retention-release-expanded.sql"
    ;;
  stop)
    if test -f "$idfile"; then
      id="$(cat "$idfile")"
      [[ "$id" =~ ^[0-9]+$ ]]
      test "$(psql_local -c "SELECT cron.unschedule($id)")" = t
      test "$(psql_local -c "SELECT count(*) FROM cron.job WHERE jobid=$id")" = 0
      rm -f "$idfile"
      echo 'PASS: R4.2-C2I disposable scheduler unscheduled'
    fi
    ;;
  *) exit 2 ;;
esac
