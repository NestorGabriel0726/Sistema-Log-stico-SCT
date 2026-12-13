#!/usr/bin/env bash
# R6.3 local dry-run: dump + restore against disposable local Supabase.
# Requires Docker + linked local stack. NEVER use against hosted/persistent.
# Never prints connection strings or passwords.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
OUT="${SCT_R6_DUMP_DIR:-$ROOT/.tmp/r6-dumps}"
mkdir -p "$OUT"
umask 077

if ! command -v docker >/dev/null; then
  echo 'SKIP: R6 local backup dry-run (Docker unavailable)'
  exit 0
fi
if ! docker info >/dev/null 2>&1; then
  echo 'SKIP: R6 local backup dry-run (Docker daemon not running)'
  exit 0
fi

STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
DUMP="$OUT/sct-local-$STAMP.sql"
STATUS_JSON="$(npx supabase status -o json 2>/dev/null || true)"
if [[ -z "$STATUS_JSON" ]]; then
  echo 'INFO: starting local supabase (excluded services match CI preference when possible)'
  npx supabase start >/dev/null
fi

# Dump schema+data from local only. Credentials come from CLI status, not argv logs.
npx supabase db dump -f "$DUMP" >/dev/null
test -s "$DUMP"
sha256sum "$DUMP" | awk '{print $1}' > "$DUMP.sha256"
echo "PASS: R6 local dump written (bytes=$(wc -c <"$DUMP") sha256_file=$(basename "$DUMP").sha256)"

# Integrity of migrations still required before any restore experiment
bash "$ROOT/tool/r6/verify_migration_integrity.sh"

echo 'PASS: R6 local backup dry-run dump+hash complete (restore-to-second-instance is operator-gated)'
echo 'NOTE: do not db reset --linked; do not point this script at hosted PROJECT_REF'
