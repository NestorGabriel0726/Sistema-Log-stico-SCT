#!/usr/bin/env bash
# Assert the Android instrumentation log contract for R3.6-F4 I5.
# Does not weaken acceptance: both the PASS marker and INSTRUMENTATION_CODE: -1
# are mandatory. Optional SCT_AM_EXIT wrapper status may be 0 or 255 (RESULT_OK).
set -euo pipefail
LOG="${1:?instrumentation log path required}"
test -f "$LOG"
if ! grep -Fq 'PASS: R3.6-F4 AndroidKeyStore non-exportable key, loss, revoke, no silent regeneration' "$LOG"; then
  echo "::error::Missing AndroidKeyStore PASS marker in $LOG"
  exit 1
fi
if ! grep -Fq 'INSTRUMENTATION_CODE: -1' "$LOG"; then
  echo "::error::Missing INSTRUMENTATION_CODE: -1 in $LOG"
  exit 1
fi
if grep -E 'F4_KEYSTORE_FAILED|INSTRUMENTATION_FAILED|INSTRUMENTATION_CODE: 0' "$LOG" >/dev/null; then
  echo "::error::Instrumentation failure marker present in $LOG"
  exit 1
fi
if grep -E '^SCT_AM_EXIT:' "$LOG" >/dev/null; then
  if ! grep -Eq '^SCT_AM_EXIT:(0|255)$' "$LOG"; then
    echo "::error::Unexpected SCT_AM_EXIT status in $LOG"
    exit 1
  fi
fi
echo 'PASS: R3.6-F4 instrumentation log contract verified'
