#!/usr/bin/env bash
# Validates M612 CAPTURE arm markers in the Realtime SDK log (real open_snapshot RPC).
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
log="${1:-${RUNNER_TEMP}/r33-sdk-validation.log}"
test -f "$log"
rounds="${SCT_M84_CAPTURE_ROUNDS:-3}"
for arm in A_original_rls B_m83_identity C_m84_applied D_m84_rollback; do
  for ((r = 1; r <= rounds; r++)); do
    grep -Fq "M612_CAPTURE_ARM=$arm round=$r " "$log" || {
      echo "MISSING_CAPTURE_ARM:$arm round=$r" >&2
      exit 1
    }
  done
done
grep -Ec 'M612_CAPTURE_ARM=.* outcome=(ok|error)' "$log" | grep -qx "$((4 * rounds))" || {
  echo "CAPTURE_MEASUREMENT_COUNT_MISMATCH expected=$((4 * rounds))" >&2
  grep 'M612_CAPTURE_ARM=' "$log" | tail -20 >&2 || true
  exit 1
}
grep -Fq 'PASS: M612 CAPTURE arms A/B/C/D measured via signed HTTP open_snapshot' "$log"
echo "PASS: M612 CAPTURE compare log markers present"