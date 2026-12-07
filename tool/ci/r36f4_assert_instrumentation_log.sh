#!/usr/bin/env bash
# Assert the Android instrumentation log contract for R3.6-F4 I5.
# Mandatory, exact and unique markers only. No weakened acceptance.
set -euo pipefail
LOG="${1:?instrumentation log path required}"
test -f "$LOG"

count_exact() {
  local pattern="$1"
  grep -cE "$pattern" "$LOG" || true
}

pass_count="$(count_exact 'PASS: R3\.6-F4 AndroidKeyStore non-exportable key, loss, revoke, no silent regeneration')"
code_ok_count="$(count_exact '^INSTRUMENTATION_CODE: -1$')"
code_any_count="$(count_exact '^INSTRUMENTATION_CODE: ')"
exit_any_count="$(count_exact '^SCT_AM_EXIT:')"
exit_ok_count="$(count_exact '^SCT_AM_EXIT:(0|255)$')"
fail_count="$(count_exact 'F4_KEYSTORE_FAILED|INSTRUMENTATION_FAILED|^INSTRUMENTATION_CODE: 0$|sct_keystore=FAIL')"
bundle_pass_count="$(count_exact 'INSTRUMENTATION_RESULT: sct_keystore=PASS')"

if [ "$pass_count" != 1 ]; then
  echo "::error::Expected exactly one AndroidKeyStore PASS marker (found $pass_count) in $LOG"
  exit 1
fi
if [ "$code_ok_count" != 1 ]; then
  echo "::error::Expected exactly one INSTRUMENTATION_CODE: -1 (found $code_ok_count) in $LOG"
  exit 1
fi
if [ "$code_any_count" != 1 ]; then
  echo "::error::Unexpected or duplicate INSTRUMENTATION_CODE lines (found $code_any_count) in $LOG"
  exit 1
fi
if [ "$exit_any_count" != 1 ] || [ "$exit_ok_count" != 1 ]; then
  echo "::error::Expected exactly one SCT_AM_EXIT of 0 or 255 (any=$exit_any_count ok=$exit_ok_count) in $LOG"
  exit 1
fi
if [ "$fail_count" != 0 ]; then
  echo "::error::Instrumentation failure/contradiction markers present in $LOG"
  exit 1
fi
if [ "$bundle_pass_count" -lt 1 ]; then
  echo "::error::Missing raw bundle field INSTRUMENTATION_RESULT: sct_keystore=PASS in $LOG"
  exit 1
fi
echo 'PASS: R3.6-F4 instrumentation log contract verified'
