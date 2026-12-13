#!/usr/bin/env bash
# R6.4/R6.5 operator checklist — prints steps; does NOT mutate hosted by default.
# Set SCT_R6_EXECUTE_HOSTED=1 only after custody + confirmed PROJECT_REF.
# Requires: SUPABASE_ACCESS_TOKEN in env (never echoed), SCT_PROJECT_REF.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"

echo '=== R6 hosted apply checklist (safe defaults) ==='
echo "1) Confirm region sa-east-1 and project name match SP (not Ohio)"
echo "2) Confirm no real PII; synthetic only"
echo "3) Export SCT_PROJECT_REF from custody (not chat)"
echo "4) Export SUPABASE_ACCESS_TOKEN from custody (not chat)"
echo "5) bash tool/r6/verify_migration_integrity.sh"
echo "6) npx supabase link --project-ref \"\$SCT_PROJECT_REF\""
echo "7) Logical dump BEFORE push (see docs/r63-backup-restore.md)"
echo "8) npx supabase db push   # versioned migrations only"
echo "9) npx supabase migration list"
echo "10) Continue Auth/RLS/Storage/Realtime proofs per docs/r6-chatgpt-remote-handoff.md"

if [[ "${SCT_R6_EXECUTE_HOSTED:-0}" != "1" ]]; then
  echo 'PASS: R6 hosted checklist printed; EXECUTE not enabled (safe)'
  exit 0
fi

: "${SCT_PROJECT_REF:?SCT_PROJECT_REF required when SCT_R6_EXECUTE_HOSTED=1}"
: "${SUPABASE_ACCESS_TOKEN:?SUPABASE_ACCESS_TOKEN required when SCT_R6_EXECUTE_HOSTED=1}"
# Never echo token or full ref in logs — only length / suffix
REF_LEN=${#SCT_PROJECT_REF}
echo "INFO: SCT_PROJECT_REF length=$REF_LEN suffix=${SCT_PROJECT_REF: -4}"
bash "$ROOT/tool/r6/verify_migration_integrity.sh"
npx supabase link --project-ref "$SCT_PROJECT_REF"
echo 'INFO: linked; operator must dump then db push explicitly (this script stops before push)'
echo 'PASS: R6 hosted link gate complete; push remains manual confirmation step'
