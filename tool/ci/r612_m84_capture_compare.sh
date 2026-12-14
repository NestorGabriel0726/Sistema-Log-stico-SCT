#!/usr/bin/env bash
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
log="${1:-${RUNNER_TEMP}/r33-sdk-validation.log}"
python3 - "$log" <<'PY'
import re, sys
from pathlib import Path
lines = Path(sys.argv[1]).read_text().splitlines()
arms = ("A_original_rls","B_m83_identity","C_m84_applied","D_m84_rollback")
expected = {(a,r) for a in arms for r in range(1,4)}
seen = {}
for line in lines:
    if "M612_CAPTURE_ARM=" not in line:
        continue
    m = re.search(r"M612_CAPTURE_ARM=(\w+) round=(\d+) outcome=(\w+).*?elapsed_ms=(\d+)(?: rows=(\d+) pages=(\d+))?", line)
    if not m:
        raise SystemExit("M612 malformed measurement")
    a,r,out,ms,rows,pages = m.groups()
    key = (a,int(r))
    if key in seen:
        raise SystemExit("M612 duplicate measurement")
    seen[key] = (out,int(ms),rows,pages)
if set(seen) != expected:
    raise SystemExit("M612 missing or unexpected measurements")
print("M612 diagnostic collection: 12 unique measurements")
for key, (out,ms,rows,pages) in seen.items():
    if out != "ok" or ms > 8000 or rows != "25013" or pages != "251":
        raise SystemExit(f"M612 performance gate failed: {key}")
if not any("PASS: M612 CAPTURE arms A/B/C/D measured via signed HTTP open_snapshot" in x for x in lines):
    raise SystemExit("M612 mandatory parity/cleanup marker missing")
print("PASS: M612 CAPTURE compare successful measurements, exact volumes and 8s budget")
PY
