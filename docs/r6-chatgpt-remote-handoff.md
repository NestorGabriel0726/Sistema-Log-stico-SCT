# R6 — ChatGPT remote handoff packet (Supabase São Paulo)

**Audience:** ChatGPT (or operator) with Supabase integration.  
**Branch tip baseline:** `844c2089771e0b9cea7f066ff73263bb9991f882` (11/11 CI; offline exhaustion package) on `sct/r5-integrated`. Prior green empty-retrigger `ed571e4`. Functional R5 evidence: `290f065`.  
**Agent blocker:** `R6-HOST-AUTH` — Cursor agent has no hosted login; this packet is the remote continuation.

### Global hard rules
- Region preference: **sa-east-1** (SP). Confirm project ID before every mutate.
- **No** paid spend / plan upgrade without explicit Nestor approval.
- **No** real congregation data; synthetic only. **No** destroy of other projects (Ohio).
- **No** rewrite of historical migrations; 83 files byte-for-byte (`docs/r61-migration-hashes.json`).
- **No** Push/FCM/worker real; **no** F5; **no** R7; **no** Beta publish to real users.
- **Never** print `service_role`, DB passwords, JWTs, or connection strings.
- Env vars only: `SCT_PROJECT_REF`, `SUPABASE_ACCESS_TOKEN`, `SUPABASE_ANON_KEY` (publishable), optional dump paths.

---

## Already homologated locally / CI (do not re-invent)

| Stage | Status | Artifact |
|-------|--------|----------|
| R6.1 Inventory | Local/doc + CI tip green | `docs/r61-infra-inventory.md` |
| R6.2 Sizing | Documentary (Free vs Beta) | `docs/r62-sizing.md` |
| R6.3 Backup procedure | Documentary; local dry-run script (Docker-gated) | `docs/r63-backup-restore.md`, `tool/r6/local_backup_restore_dryrun.sh` |
| R6.4 Migration ledger | **83/83 hash verify OK** offline | `docs/r64-migrations-compat.md`, `tool/r6/verify_migration_integrity.sh` |
| R6.5–R6.11 plans/runbooks | Documentary only | `docs/r65-*.md`, `docs/r66-r69-*.md`, `docs/r610-r611-*.md` |
| CAPTURE 57014 class | Investigated; residual CI stress | `docs/r6-capture-57014-investigation.md` |
| R5 J01–J12 / R58 / M83 | Functional tip `290f065` | `docs/r58-integrated-homologation.md` |

**Still need hosted confirmation:** everything below. R6 is **NOT** integrally homologated until these succeed with evidence.

---

## R6.3 hosted backup proof (pending)

| Field | Content |
|-------|---------|
| Blocker | `R6-HOST-AUTH` (+ `R6-COST-BACKUP-AUTO` if expecting automatic daily backups on Free) |
| Prerequisites | Confirmed `SCT_PROJECT_REF`; token; empty or known synthetic DB; dump directory 0600 off-repo |
| Commands | `bash tool/r6/verify_migration_integrity.sh` → `npx supabase link --project-ref "$SCT_PROJECT_REF"` → `npx supabase db dump -f "sct-sp-$STAMP.sql"` → `sha256sum … > ….sha256` |
| Success | Non-empty dump; SHA-256 file; no secrets in git |
| Failure | Auth errors → stop; never `db reset --linked` |
| Recovery | Re-login; confirm ref; retry dump |
| NOT | PITR enable without Nestor spend approval; dump commit to git |

---

## R6.5 Homologation env + apply (pending)

| Field | Content |
|-------|---------|
| Blocker | `R6-HOST-AUTH` |
| Prerequisites | SP project; Free OK per sizing; synthetic-only; dump taken (R6.3) |
| Commands | `export SCT_R6_EXECUTE_HOSTED=1` only when ready → `bash tool/r6/hosted_apply_checklist.sh` → operator confirms → `npx supabase db push` → `npx supabase migration list` |
| Success | Remote shows **83** migrations; M82/M83 versions present; markers in `tool/r6/remote_smoke_markers.md` Integrity section |
| Failure | Mid-apply SQL error → stop; restore from dump; **do not** hand-edit schema |
| Recovery | Dump restore to new disposable project preferred |
| NOT | Touch Ohio; Dashboard Table Editor “fixes”; force rewrite migrations |

---

## R6.6 Auth (pending)

| Field | Content |
|-------|---------|
| Blocker | `R6-HOST-AUTH`; optional SMTP cost blocker |
| Prerequisites | Migrations applied; Dashboard access |
| Commands / UI | Enable confirm email; Custom SMTP; password ≥8–10; Google OAuth clients in Dashboard only; redirect allowlist (localhost + `com.projeto_nestor.transport_logistics://login-callback/` + `://invite`) |
| App defines | `SCT_AUTH_MODE=supabase` `SCT_BACKEND=local` `SUPABASE_URL=https://$SCT_PROJECT_REF.supabase.co` `SUPABASE_ANON_KEY=$SUPABASE_ANON_KEY` |
| Success | Markers Auth section in `remote_smoke_markers.md` |
| Failure | SMTP missing → document; do not use built-in SMTP for real invites |
| NOT | Embed secrets in repo; enable service_role in Flutter |

---

## R6.7 Security / RLS (pending)

| Field | Content |
|-------|---------|
| Blocker | `R6-HOST-AUTH` (needs applied schema) |
| Prerequisites | Auth synthetic users for admin/coord/helper/captain |
| Commands | Run authorized smokes / SQL-as-JWT proofs equivalent to local pgTAP intents; check Advisors (security) |
| Success | Isolation + captain finance deny + helper receipt read-only markers |
| Failure | Advisor critical → new **incremental** migration only after disposable repro |
| NOT | Disable RLS; grant `service_role` to clients |

---

## R6.8 Storage receipts (pending)

| Field | Content |
|-------|---------|
| Blocker | `R6-HOST-AUTH` |
| Prerequisites | Migrations include `payment-receipts` private 10MiB |
| Commands | Coordinator upload synthetic PNG via SDK; helper read+digest; captain deny |
| Success | Storage markers in `remote_smoke_markers.md` |
| Failure | Bucket missing → confirm migration apply; do not public-bucket |
| NOT | Store real IDs/PII; skip object backup plan before real money |

---

## R6.9 Realtime in-app-only (pending)

| Field | Content |
|-------|---------|
| Blocker | `R6-HOST-AUTH` |
| Prerequisites | Dashboard Realtime: **Allow public access = OFF** |
| Commands | Authenticated private channel join OK; anonymous public rejected; confirm Push RPCs fail-closed |
| Success | Realtime/Beta markers |
| Failure | Public access still on → disable before pilot |
| NOT | Arm FCM/Push; Cloud Run workers; F4 E2–E8 resume |

---

## R6.10 Perf / monitoring (pending samples)

| Field | Content |
|-------|---------|
| Blocker | `R6-HOST-AUTH` for hosted samples |
| Prerequisites | Live project |
| Commands | Record Dashboard: DB size vs 500MB, Storage vs 1GB, egress, Realtime peak |
| Success | Usage under Free quotas for synthetic Beta |
| Failure | Approaching caps → stop load; ask Nestor before upgrade |
| NOT | Run 5001 CAPTURE on Free; raise statement_timeout |

---

## R6.11 Beta prep (pending controlled build)

| Field | Content |
|-------|---------|
| Blocker | Auth+URL custody; still **no real-user publish** |
| Prerequisites | R6.5–R6.9 green markers |
| Commands | Flutter build with publishable dart-defines only; operator dry-run |
| Success | Install notes; synthetic multi-user OK |
| NOT | Store listing / real congregation; billing |

---

## Suggested ChatGPT execution order

1. Verify custody vars present (lengths only).  
2. `bash tool/r6/verify_migration_integrity.sh`  
3. Link + dump (R6.3)  
4. `db push` (R6.5)  
5. Auth dashboard (R6.6)  
6. RLS/Storage/Realtime smokes (R6.7–R6.9)  
7. Usage snapshot (R6.10)  
8. Return evidence pack (markers + migration list counts) **without secrets** to Cursor agent for R6.12 consolidation.

## Return format for Cursor agent

```text
PROJECT_REF_SUFFIX=....
MIGRATION_COUNT=83
MARKERS<<EOF
PASS: ...
EOF
BLOCKERS<<EOF
...
EOF
SPEND=none|pending-approval:...
```
