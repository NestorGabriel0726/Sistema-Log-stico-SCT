# R6.3 — Backup / restore procedure (Free-first)

Date: 2026-12-13. Branch: `sct/r5-integrated`. Status: **procedure defined**; **remote exercise blocked** (R6-HOST-AUTH). No paid plan/PITR purchased.

Companion: [r62-sizing.md](r62-sizing.md), [r61-infra-inventory.md](r61-infra-inventory.md), [deployment.md](deployment.md).

Public sources: [Database Backups](https://supabase.com/docs/guides/platform/backups), [Free plan backups FAQ](https://supabase.com/kb/faqs/platform/free-plan-backups).

## 1. Facts that constrain the plan

1. Free plan: **no automatic daily backups**; Supabase recommends regular CLI `db dump` + off-site copies.
2. Paid Pro+: automatic daily backups (retention by plan). PITR is a **paid add-on** (~USD 100/mo for 7 days) — needs Nestor approval (blocker R6-COST-PITR / R6-COST-BACKUP-AUTO).
3. Database backups **do not include Storage object bytes** — only `storage.objects` metadata. Receipt files need a **separate** object backup strategy before real financial data.
4. Restoring a backup **replaces** project DB state; downtime expected; custom role passwords may need reset after restore.
5. Deleting a project permanently removes data **and** backups — never delete SCT projects in R6.
6. This agent has **no** Supabase access token; dump/restore against SP is **not executed** here.

## 2. Objectives for R6 homologation (synthetic)

| Objective | Free-path control | Paid path (blocked until approved) |
|-----------|-------------------|-------------------------------------|
| Recover schema after bad migrate | Pre-apply dump + migration ledger hashes | Dashboard daily backup / PITR |
| Recover synthetic rows | Logical dump of `public` (+ auth if needed) | Daily / PITR |
| Recover receipt bytes | Object sync of `payment-receipts` bucket (when provisioned) | Same + off-site |
| Prove restore works | Restore into **disposable** project or local Docker — never Ohio | Restore-to-new-project per docs |

## 3. Pre-mutate checklist (before any hosted `db push`)

1. Confirm project ref matches SP (sa-east-1) — typed twice; written only in safe custody, not chat logs.
2. Confirm plan Free; note pause risk.
3. `supabase migration list` / linked status: remote history empty or compatible.
4. Take **logical dump** to encrypted off-site path (operator machine), permissions 0600.
5. Record dump SHA-256, UTC timestamp, git HEAD, migration count (83), operator initials.
6. Only then apply versioned migrations.

## 4. Logical dump procedure (operator; no secrets in repo)

```text
# After authorized login + link to confirmed PROJECT_REF (never commit token/ref if policy forbids)
npx supabase db dump -f "sct-sp-YYYYMMDDThhmmssZ.sql"
# Optional roles/auth as required by current CLI flags — review --help on pinned CLI
sha256sum sct-sp-YYYYMMDDThhmmssZ.sql > sct-sp-YYYYMMDDThhmmssZ.sql.sha256
# Store dump + digest off-site; do not commit dumps to git
```

Local disposable practice (when Docker available): dump after `supabase db reset`, restore into a second local instance, compare migration hashes and spot-check RLS/pgTAP — **does not** replace hosted proof.

## 5. Restore procedure (disaster / drill)

1. Prefer **restore to a new disposable project** when preserving current state (per Supabase docs).
2. Never restore onto Ohio / unrelated projects.
3. After restore: reset custom role passwords if used; re-check Auth URL allowlist; re-verify Storage objects separately.
4. Re-run smoke: Auth sign-in synthetic user, one RPC, one Storage round-trip (when bucket exists), Realtime private admission.
5. Record evidence SHA / dump digest / project ref custody id — no connection strings in tickets.

## 6. Storage receipts backup (mandatory before real money)

| Layer | Content | Free-path method |
|-------|---------|------------------|
| DB | `payment_receipts` rows + `storage.objects` metadata | Included in `db dump` |
| Objects | JPEG/PNG/WebP/PDF bytes in `payment-receipts` | Periodic authenticated sync to encrypted off-site (S3/R2/local vault) — **not** implemented in this doc commit; required before R9 real receipts |
| GC / tombstones | R5.4 receipt GC semantics | Preserve fail-closed; backup after GC drills |

## 7. Drill status this run

| Drill | Status |
|-------|--------|
| Document Free vs paid backup gap | Done |
| Hosted `db dump` of SP | **Blocked** R6-HOST-AUTH |
| Local dump/restore practice in agent VM | **Blocked** — Docker unavailable here |
| PITR enable | **Not requested** (cost) |
| Storage object backup tooling | Deferred until bucket provisioned + custody |

## 8. R6.3 decision

**R6.3 procedure APPROVED for technical advance to R6.4** (migration compat ledger / apply criteria). Remote backup **exercise** remains open until auth + confirmed project ID. No purchase. No hosted mutate. No weakening of local CI backup-related gates.
