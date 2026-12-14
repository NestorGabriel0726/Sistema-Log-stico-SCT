#!/usr/bin/env bash
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
port="${PGPORT:-54322}"
name="$(docker ps --filter "publish=${port}" --format '{{.Names}}' | sed -n '1p')"
test -n "$name"
out="${1:-docs/r612-security-definer-audit.csv}"
mkdir -p "$(dirname "$out")"
docker exec -i "$name" psql -U supabase_admin -d postgres -v ON_ERROR_STOP=1 -Atf - \
  < supabase/ci/r612_security_definer_inventory.sql > "$out"
echo "Wrote $out ($(wc -l < "$out") lines)"