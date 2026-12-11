#!/usr/bin/env bash
# P6-D: EXIT trap restores fail-closed after deliberate failure mid-window.
# Independent child process verifies restoration; original exit code preserved.
# Bash is complementary to Dart finally proofs — not a substitute.
set -euo pipefail
umask 077
test "${GITHUB_ACTIONS:-}" = true
test "${SCT_BETA_INAPP_ONLY:-}" = "1"
test "$(git rev-parse HEAD)" = "${GITHUB_SHA:?}"
export PGHOST=127.0.0.1 PGPORT=54322 PGDATABASE=postgres PGUSER=postgres PGPASSWORD=postgres
marker="$RUNNER_TEMP/beta-push-exit-trap.marker"
partial_marker="$RUNNER_TEMP/beta-push-exit-partial.marker"
rm -f "$marker" "$partial_marker"

# Child: enter disposable window fully, then abort with known code 42.
set +e
(
  set -euo pipefail
  # shellcheck source=tool/ci/beta_push_disposable_window.sh
  . tool/ci/beta_push_disposable_window.sh
  beta_push_disposable_enter
  test "$(psql -XAtqw -v ON_ERROR_STOP=1 -c "SELECT (push_enqueue_enabled AND device_register_enabled)::int FROM sct_push_private.beta_policy WHERE singleton")" = 1
  printf 'opened\n' > "$marker"
  exit 42
)
rc=$?
set -e
test "$rc" = 42
test -f "$marker"
# Independent process (not the trapped shell) must observe fail-closed.
bash tool/ci/beta_push_failclosed_verify.sh

# Partial-open fault on the real helper: after first policy flip, before open ends.
set +e
(
  set -euo pipefail
  # shellcheck source=tool/ci/beta_push_disposable_window.sh
  . tool/ci/beta_push_disposable_window.sh
  export BETA_PUSH_ENTER_FAULT_STAGE=after_first_flip
  export BETA_PUSH_ENTER_FAULT_MARKER="$partial_marker"
  beta_push_disposable_enter
  echo 'unexpected complete open after partial fault' >&2
  exit 99
)
rc=$?
set -e
test "$rc" = 43
test -f "$partial_marker"
grep -Fq 'stage=after_first_flip' "$partial_marker"
bash tool/ci/beta_push_failclosed_verify.sh

# P6-E sensitivity (isolated): open without EXIT trap, abort without restore →
# independent verify must fail; then emergency restore and continue.
set +e
(
  set -euo pipefail
  psql -Xqw -v ON_ERROR_STOP=1 -f supabase/ci/beta_push_disposable_enable.sql
  exit 42
)
rc=$?
set -e
test "$rc" = 42
set +e
bash tool/ci/beta_push_failclosed_verify.sh >/dev/null 2>&1
verify_rc=$?
set -e
test "$verify_rc" -ne 0
# Emergency restore only after recording the sensitivity failure.
psql -Xqw -v ON_ERROR_STOP=1 -f supabase/ci/beta_push_disposable_disable.sql
bash tool/ci/beta_push_failclosed_verify.sh
echo 'PASS: Beta disposable EXIT trap restored fail-closed after injected faults'
