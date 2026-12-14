# R6.5 — Homologation environment (planning)

Date: 2026-12-14. Branch: `sct/r5-integrated`. Status: **dry-run written**; **link and db push blocked** until explicit hosted release.

Depends on: [r61-infra-inventory.md](r61-infra-inventory.md), [r62-sizing.md](r62-sizing.md), [r63-backup-restore.md](r63-backup-restore.md), [r64-migrations-compat.md](r64-migrations-compat.md).

## 1. Target

| Field | Required |
|-------|----------|
| Project | Sistema Coordenado de Transporte (SP) |
| Region | `sa-east-1` |
| Plan | Free unless Nestor approves paid |
| Data | Synthetic only — no real congregation PII |
| Clients | Auth dart-defines with **publishable** key only; `SCT_BACKEND` stays local until operational remote cutover is separately authorized |
| Scope | In-app-only Beta; Push OFF |

## 2. Operator unlock sequence (when custody exists)

1. Place access token / project ref in **safe custody** (Cursor App Secrets or operator env) — never paste into chat.
2. Confirm project ID aloud by last 4 chars only if needed; full ref stays in custody.
3. `npx supabase projects list` → match name + region.
4. `npx supabase link --project-ref <from-custody>`.
5. Verify empty or compatible migration history (R6.4).
6. R6.3 dump → R6.4 push → R6.6 Auth dashboard → R6.7 RLS smoke → R6.8 Storage → R6.9 Realtime private_only.
7. Record evidence without secrets.

## 3. Synthetic seed policy

- Two congregations max for negatives; one primary event; two days; two vehicles.
- Roles: admin, coordinator, helper, captain, captain helper (+ member/external negatives).
- Financial amounts in integer cents; receipts synthetic PNG under 2 MB.
- No production emails; use Auth test users / plus-addressing on owned domain only after SMTP configured.
- Cleanup RPCs / delete guards respected; no `TRUNCATE` of auth schema.

## 4. Pause / Free hygiene

- Free pauses after 1 week idle — schedule a weekly synthetic login or accept pause during gaps.
- Do not create a third free project if quota is full (Ohio + SP).

## 5. Status

| Action | Status |
|--------|--------|
| Checklist authored | Done |
| Project identity read | Done — suffix `mjwn`, `sa-east-1`, Postgres 17.12, SCT history absent, 0 public tables, `pg_database_size` 11155123 |
| Link / db push | Blocked — no `SCT_R6_EXECUTE_HOSTED` |

## 6. Dry-run (not executed against the hosted project)

1. Confirm the target is São Paulo, suffix `mjwn`, region `sa-east-1`. Refuse any other ref, including Ohio.
2. `bash tool/r6/verify_migration_integrity.sh` must print PASS for 83 files and aggregate `8343dfad6827dd6666eab823463e9c6172b4393614eb379e294053fb6e9bf3ef`.
3. M82 file `20261212212959_r54_financial_identity_sets.sql` hash `16ed9b5adf72e2f7c13c5baf50533229b295490e19d5584118a5a1c771222922`.
4. M83 file `20261213005021_r54_legacy_summary_lateral.sql` hash `7a335834a3e34a7a74795d8b985c8093440d40f4cad393dc96d83c91588b5256`.
5. `bash tool/r6/hosted_apply_checklist.sh` with `SCT_R6_EXECUTE_HOSTED` unset. It prints the steps and exits 0 before link or push.
6. Do not run `supabase link`, `db push`, `db reset --linked`, or a hosted dry-run until the operator explicitly releases the hosted apply.

## 7. Apply plan after that release

1. Re-read the catalog. Stop if SCT history is already present, `public` is not empty, or the database size moved without a recorded cause.
2. The R6.3 archive is the empty pre-apply snapshot. Do not take another dump unless that catalog check fails.
3. Link only the suffix `mjwn`. Token and database password stay in operator custody and are never printed.
4. `npx supabase db push` applies the 83 historical migrations in ledger order. Do not edit those files.
5. `npx supabase migration list` must show 83 remote versions. Recompute M82 and M83 hashes from the files that were applied.
6. Post-install, read only: extensions pgcrypto 1.3, uuid-ossp 1.1, pg_stat_statements 1.11, plpgsql 1.0, supabase_vault 0.3.2; bucket `payment-receipts` private; advisors recorded, not silently rewritten.
7. Recovery: stop. Do not hand-edit the hosted database. Do not run `db reset --linked`. Do not restore the empty dump onto São Paulo unless a later explicit decision says the failed push must be abandoned. The encrypted archive remains the recovery source for that decision.

## 8. Decision

**R6.5 dry-run is prepared and not executed.** Checkpoint `533df41` completed 11/11 jobs, including the CAPTURE step. That result does not release the hosted apply. R6.6–R6.12 stay documentary until integral R6.3 sign-off and an explicit hosted-apply authorization. No hosted write in this preparation.
