# R6.4 — 83 migrations hosted compatibility

Date: 2026-12-13. Branch: `sct/r5-integrated`. Status: **local ledger + apply criteria ready**; **hosted apply not executed** (R6-HOST-AUTH).

Ledger: [r61-migration-hashes.json](r61-migration-hashes.json) · inventory [r61-infra-inventory.md](r61-infra-inventory.md). Backup gate: [r63-backup-restore.md](r63-backup-restore.md).

## 1. Non-negotiables

1. Preserve all **83** migration files **byte-for-byte** (sha256 + git blob in ledger).
2. **Never rewrite** historical migrations. New migration only if a **proven hosted gap** remains after apply, is incremental, tested in disposable CI, and justified in writing.
3. Do not use Dashboard Table Editor to “fix” schema.
4. Do not `supabase db reset --linked` against SP.
5. Confirm project ID (SP / sa-east-1) before any mutate.
6. Push/FCM stay fail-closed (migrations `20261211013000`–`20261211023000` must remain).

## 2. Local integrity (this tip)

| Check | Result |
|-------|--------|
| File count | 83 |
| Aggregate ordered sha256 | `8343dfad6827dd6666eab823463e9c6172b4393614eb379e294053fb6e9bf3ef` |
| Aggregate ordered git blobs | `3286309c310caf8b21a9100c635d59bd549aa40551e60dc66cb812f334fe79b2` |
| M82 sha256 | `16ed9b5adf72e2f7c13c5baf50533229b295490e19d5584118a5a1c771222922` |
| M83 sha256 | `7a335834a3e34a7a74795d8b985c8093440d40f4cad393dc96d83c91588b5256` |
| PG major expected | 17 (config + CI) |
| CI authority | Database Validation on `sct/r5-integrated` (clean reset + hashes) |

Re-verify after every docs tip: `sha256sum` each file vs JSON ledger before claiming unchanged.

## 3. Hosted apply criteria (when auth exists)

| Step | Gate |
|------|------|
| A | Project ref confirmed; region sa-east-1; not Ohio |
| B | Remote migration history empty **or** exact prefix match of first N versions with identical checksums |
| C | Pre-apply logical dump recorded (R6.3) |
| D | `npx supabase db push` (or authorized equivalent) with pinned CLI family compatible with CI 3.2.0 / agent 3.6.0 — record exact version |
| E | Post-apply: `supabase migration list` shows 83 remote; spot-check M79/M82/M83 names |
| F | Advisors / RLS smoke (R6.7); Storage bucket present from migration (R6.8); Realtime private setting (R6.9) |
| G | If apply fails mid-way: stop; restore from dump; do not hand-edit |

**Divergence handling:** If hosted Postgres/extensions/Realtime version rejects a statement, capture exact error (sanitized). Prefer configuration fix or **new incremental migration** only after disposable reproduction. Never edit files already applied in CI history.

## 4. Compatibility risks to watch

| Area | Risk | Mitigation |
|------|------|------------|
| `security_invoker` views | Older hosted PG behavior | PG17 required |
| Realtime `messages` policy | Pre-existing policies conflict | Migration fails closed — review, do not DROP casually |
| Storage bucket create | Idempotency / already-exists | Follow migration semantics; no Dashboard duplicate |
| Auth schema | Managed by Supabase | Domain migrations must not break auth |
| Push suspend | Accidental enable | Keep fail-closed defaults; Beta CI flags |

## 5. Execution status this run

| Item | Status |
|------|--------|
| Local ledger published | Done (R6.1) |
| Hosted empty-state confirm | Blocked R6-HOST-AUTH |
| Hosted `db push` | Not run |
| New migration | None |

## 6. R6.4 decision

**R6.4 local compatibility package APPROVED.** Hosted apply remains a gated R6.5+ action. Technical advance to R6.5 planning docs is allowed; **no remote mutate** until custody unlocks R6-HOST-AUTH.
