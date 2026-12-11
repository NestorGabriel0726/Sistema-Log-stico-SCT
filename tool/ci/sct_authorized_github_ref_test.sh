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

reject ''
reject 'refs/heads/sct/r36f4-preflight'
reject 'refs/heads/main'
reject 'refs/heads/sct/android-web-windows-extra'
reject 'refs/heads/cursor/r36f4-native-transport-9b59-evil'
reject 'refs/heads/sct/beta-inapp-only-extra'
reject 'refs/heads/cursor/*'
reject 'sct/android-web-windows'
reject 'refs/tags/sct/android-web-windows'

echo 'PASS: R3.6-F4 authorized GITHUB_REF allowlist accepts three refs and rejects others'
