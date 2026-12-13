#!/usr/bin/env bash
# R6 offline: verify 83 migrations match docs/r61-migration-hashes.json.
# Never prints secrets. Exit 0 only on full match.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
LEDGER="$ROOT/docs/r61-migration-hashes.json"
MIG="$ROOT/supabase/migrations"
test -f "$LEDGER"
test -d "$MIG"
python3 - "$LEDGER" "$MIG" <<'PY'
import hashlib, json, sys
from pathlib import Path
ledger=json.loads(Path(sys.argv[1]).read_text())
mig=Path(sys.argv[2])
files=sorted(mig.glob('*.sql'))
by={f['name']:f for f in ledger['files']}
assert len(files)==83, f'count={len(files)}'
assert len(by)==83, f'ledger={len(by)}'
for f in files:
    data=f.read_bytes()
    h=hashlib.sha256(data).hexdigest()
    e=by[f.name]
    assert e['sha256']==h and e['bytes']==len(data), f'drift {f.name}'
agg=hashlib.sha256(''.join(by[f.name]['sha256'] for f in files).encode()).hexdigest()
assert agg=='8343dfad6827dd6666eab823463e9c6172b4393614eb379e294053fb6e9bf3ef'
print('PASS: R6 migration integrity 83/83 sha256 ledger match')
print(f'PASS: R6 aggregate_sha256={agg}')
PY
