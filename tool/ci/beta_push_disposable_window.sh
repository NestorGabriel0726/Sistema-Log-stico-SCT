#!/usr/bin/env bash
# Source-only helper for Beta in-app-only disposable Push windows.
# Validates local CI identity and installs an EXIT trap that restores
# fail-closed policy even when a suite aborts mid-window.
# No hosted target, no credentials, no network beyond local psql.
set -euo pipefail
umask 077

beta_push_disposable_leave() {
  psql -Xqw -v ON_ERROR_STOP=1 -f supabase/ci/beta_push_disposable_disable.sql
}

beta_push_disposable_enter() {
  test "${GITHUB_ACTIONS:-}" = true
  test "$(git rev-parse HEAD)" = "${GITHUB_SHA:?}"
  test "${PGHOST:-}" = "127.0.0.1"
  test "${PGPORT:-}" = "54322"
  test "${PGDATABASE:-}" = "postgres"
  test "${PGUSER:-}" = "postgres"
  trap beta_push_disposable_leave EXIT
  psql -Xqw -v ON_ERROR_STOP=1 -f supabase/ci/beta_push_disposable_enable.sql
}
