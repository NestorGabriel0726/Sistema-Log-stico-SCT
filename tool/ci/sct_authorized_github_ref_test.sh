#!/usr/bin/env bash
# Local/CI contract: authorized refs pass; every other ref fails closed.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd -P)"
HELPER="$ROOT/tool/ci/sct_authorized_github_ref.sh"
test -f "$HELPER"

accept() {
  local ref="$1"
  GITHUB_REF="$ref" bash "$HELPER"
}

reject() {
  local ref="$1"
  if GITHUB_REF="$ref" bash "$HELPER" 2>/dev/null; then
    echo "::error::Unauthorized ref was accepted: $ref" >&2
    exit 1
  fi
}

accept 'refs/heads/sct/android-web-windows'
accept 'refs/heads/cursor/r36f4-native-transport-9b59'
accept 'refs/heads/sct/beta-inapp-only'
accept 'refs/heads/sct/r5-integrated'

reject ''
reject 'refs/heads/sct/r36f4-preflight'
reject 'refs/heads/main'
reject 'refs/heads/sct/android-web-windows-extra'
reject 'refs/heads/cursor/r36f4-native-transport-9b59-evil'
reject 'refs/heads/sct/beta-inapp-only-extra'
reject 'refs/heads/sct/r5-integrated-extra'
reject 'refs/heads/sct/r5-integrate'
reject 'refs/tags/sct/r5-integrated'
reject 'sct/r5-integrated'
reject 'refs/heads/cursor/*'
reject 'sct/android-web-windows'
reject 'refs/tags/sct/android-web-windows'

echo 'PASS: R3.6-F4 authorized GITHUB_REF allowlist accepts four refs and rejects others'

# Fail closed if a later edit adds a Beta-only condition but forgets R5.
# Exact branch lists and predicates are checked without evaluating YAML code.
python3 - "$ROOT" <<'PY'
from pathlib import Path
import subprocess
import sys

root = Path(sys.argv[1])
beta = "sct/beta-inapp-only"
r5 = "sct/r5-integrated"
workflow_names = {
    "flutter.yml", "r36f2-firebase-probe.yml", "r36f4-secret-scan.yml",
    "r36f4-session-gate-preflight.yml", "supabase-database-validation.yml",
    "supabase-realtime-validation.yml",
}
for name in sorted(workflow_names):
    path = root / ".github/workflows" / name
    lines = path.read_text().splitlines()
    hits = [i for i, line in enumerate(lines) if beta in line and not line.lstrip().startswith("#")]
    assert hits, f"missing Beta branch in {name}"
    for i in hits:
        line = lines[i]
        if line.strip() == "- " + beta:
            assert i + 1 < len(lines) and lines[i + 1].strip() == "- " + r5, name
        else:
            assert r5 in line, f"Beta guard lacks exact R5 peer: {name}:{i+1}"
    assert not any("sct/r5-*" in line for line in lines), name

known = {".github/workflows/" + name for name in workflow_names} | {
    "tool/ci/sct_authorized_github_ref.sh", "tool/ci/sct_authorized_github_ref_test.sh",
}
p = subprocess.run(["git", "grep", "-l", "-F", beta, "--", ".github/workflows",
                    "tool/ci", "supabase/ci", "supabase/tests", "scripts"],
                   cwd=root, capture_output=True, text=True)
assert p.returncode == 0, "cannot audit tracked Beta references"
for name in p.stdout.splitlines():
    if Path(name).suffix in {".sh", ".py", ".yml", ".yaml", ".sql", ".dart", ".mjs", ".js", ".ts", ".ps1"}:
        assert name in known, f"unreviewed executable Beta ref: {name}"
print("PASS: R5 exact CI ref parity for all six workflows and audited guards")
PY
