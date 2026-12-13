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

## 9. R6.3 execution-path review — 2026-12-13 (supersedes earlier dump-only procedure)

Evidence: [remote preflight](r6-remote-preflight-20261213.md), checkpoint `eca0f89eb050da25ecaa1487ac1c9734b1aede73`. SP active at preflight; zero domain tables/rows, zero SCT migrations, zero users/buckets/objects/Vault secrets; internal history counts 85/82/98. Empty domain state reduces risk but is not backup or recovery evidence.

### Selected no-spend path

Trusted operator workstation (Windows with WSL or equivalent, compatible pinned Supabase CLI, Docker and PostgreSQL 17 client) is preferred. Actual environment check: supabase/pg_dump/pg_restore/psql/docker/podman absent; project ref/access token/database URL/password/Pgpass variables absent. Administrative MCP provides SQL/catalog reads, not logical export or isolated restore. No credential extraction or reset attempted.

GitHub repository metadata confirms PUBLIC and default branch main. Default main tree contains no workflows. The new workflow_dispatch path is unavailable without a workflow on default branch (see [GitHub manual workflow documentation](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/manually-run-a-workflow)); main is protected by SCT scope. No new push/PR-triggered secret-bearing workflow, no change to default branch. Secrets/environment/Actions permissions metadata endpoints were rejected by connector, so existing secret custody/approval/budget not established. Official [CI backup example](https://supabase.com/docs/guides/deployment/ci/backups) expressly warns against public repo backups. Never use its auto-commit example on SCT; do not upload plaintext SQL/artifacts/logs. A future separately approved CI path would require protected environment restricted to authorized ref, manually approved execution, pinned reviewed actions/code, minimal token permissions, isolated local restore, encrypted off-repo custody controlled by operator and sanitized evidence only. Do not treat free compute as unlimited storage or approve new cost.

### Operator preflight and actual backup

1. Confirm exact SP project ref (suffix mjwn), project readiness, authenticated read-only connection identity, PostgreSQL version; recheck empty history and exact counts from the preflight before export. If state changes, stop and reevaluate scope. Obtain DB credentials only via authorized operator custody on trusted machine; no chat, repo, CI log or secret-bearing command history. No password resets. Obtain endpoint and CA from SP Dashboard; direct IPv6 or session pooler port 5432 if IPv4, validate expected project/region and TLS hostname using verify-full. Do not use Ohio or transaction-mode pooler.
2. In isolated operator working directory, verify CLI version against approved repository tooling and inspect db dump --help for exact syntax (CLI flag variants differ); use explicit remote source rather than relying on implicit link. No unreviewed package upgrades. Disable tracing, log redirection to private files, owner-only permissions (Windows equivalent ACL), encrypted destination outside repo. Verify 83 historical files using tool/r6/verify_migration_integrity.sh. Use three separate exports: --role-only, schema default, --data-only --use-copy. See [official CLI restore guide](https://supabase.com/docs/guides/platform/migrating-within-supabase/backup-restore). Default dump does not export all data/roles. Review documented managed-schema exclusions; current official examples exclude storage.buckets_vectors and storage.vector_indexes from data export, acceptable only after proving both remain empty. Record all exclusions and compare internal service versions, capture custom managed-schema changes separately if present. Record migration history separately if present (currently empty), configuration inventory separately; no secret export into evidence.
3. Use a fresh compatible disposable local Supabase PG17 instance (not SCT working DB, not SP/Ohio). Verify destination is explicitly local loopback, independent from remote source. Restore roles/schema/data in ordered transaction with psql --single-transaction --variable ON_ERROR_STOP=1 per official guide; trigger suspension, if needed by documented import procedure, applies ONLY to disposable target and must not persist in app sessions. Confirm default ACLs and managed service compatibility before import; no silently ignored errors, no blind rewriting of dumps; any compatibility correction documented and original hashes retained.
4. Calculate SHA-256 for all export files; verify digests before restoration. Record only sanitized sizes/digests, UTC, pinned versions, source/target identity class, exit codes, catalog/ACL and exact row counts of app and applicable auth/storage/realtime data. Compare source and restored domain-empty state and applicable non-managed roles/settings, separately verify managed metadata differences and document platform-owned history instead of overwriting it. Reconfirm source unchanged; capture durations; prove local restore can complete. Empty role/data logical payload may legitimately contain only SQL headers; success is verified by restore, not file size alone. Storage metadata is not object bytes; current empty object counts permit zero-object inventory marker only; recheck and establish independent protected backup of actual bytes before future real receipts. Retain encrypted backup under operator control, no dumps uploaded to GitHub.
5. Return only manifest + sanitized markers (source verified, dump roles/schema/data PASS, SHA256 verify PASS, isolated restore PASS, exact parity PASS or explained managed-only differences, source unchanged). If any proof absent or incompatible, R6.3 stays OPEN. R6.5 may not start; do not use db reset --linked. No paid service.

Decision: R6.3 investigated and operator path selected; not executed. Administrative access resolved, terminal custody/tooling and isolated restore remain blocked. No hosted mutations or CI workflow changes made. No backup evidence fabricated. Existing local_backup_restore_dryrun.sh is a dump-only rehearsal and its SKIP/PASS is not recovery proof. Earlier single db dump example does not satisfy gate.
