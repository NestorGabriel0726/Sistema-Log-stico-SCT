# R6 — Living tracker (Supabase São Paulo prep)

**Branch:** `sct/r5-integrated` only. **No merge** to main/freeze. **No R7–R10.** Beta remains in-app-only (Push/FCM/worker real OFF).

Updated: 2026-12-13.

## Authority

- R5 J12 technical acceptance approved on functional SHA `290f065203d1f164b60313da500661ab137e96bd` (docs tip `afdb389c5d15a3463e000f5277c9e94eaec3f097`).
- R6 started under separate explicit user mission authorization (this run). R5 docs that forbade auto-start of R6 remain historical for that phase; they do not block this authorized start.

## HEADs and ancestry

| Role | Value |
|------|-------|
| Checkout HEAD | `b34d0a904d99eeae88e23a1b2ea99b312c36f98b` (R6 docs tip; CI 11/11) |
| R5 functional evidence | `290f065203d1f164b60313da500661ab137e96bd` (ancestor OK) |
| R5 docs tip | `afdb389…` (ancestor OK / current tip) |
| Freeze `92123da` | ancestor OK |
| Beta `9a165e0` | ancestor OK |
| Docs tip CI | 11/11 jobs success |

## Stage board

| Stage | Objective | Status |
|-------|-----------|--------|
| R6.1 | Infra inventory / audit | **Done** — [r61-infra-inventory.md](r61-infra-inventory.md) |
| R6.2 | Sizing vs Free / pilot | **Done** — [r62-sizing.md](r62-sizing.md) |
| R6.3 | Backup / restore plan (+ exercise when authorized) | **Procedure done** — [r63-backup-restore.md](r63-backup-restore.md); exercise blocked |
| R6.4 | 83 migrations hosted compat | **Local package done** — [r64-migrations-compat.md](r64-migrations-compat.md); apply blocked |
| R6.5 | Homologation environment | **Plan done** — [r65-homologation-env.md](r65-homologation-env.md); **exec blocked** R6-HOST-AUTH |
| R6.6 | Auth dashboard / providers | **Runbook done** — [r66-r69-hosted-runbooks.md](r66-r69-hosted-runbooks.md); exec blocked |
| R6.7 | Security / RLS remote proof | Runbook done; exec blocked |
| R6.8 | Storage receipts bucket | Runbook done; exec blocked |
| R6.9 | Realtime private + in-app-only | Runbook done; exec blocked |
| R6.10 | Perf / monitoring | **Plan done** — [r610-r611-beta-perf.md](r610-r611-beta-perf.md); samples blocked |
| R6.11 | Beta prep (no real-user publish) | Plan done; no real-user publish |
| R6.12 | Final homologation report; stop | **Cannot close** until hosted stages execute or Nestor accepts partial close with explicit blockers |

## Projects (IDs without secrets)

| Project | Region | Plan (documented) | Ref visible in repo | Verified this run |
|---------|--------|-------------------|---------------------|-------------------|
| Sistema Coordenado de Transporte (SP) | `sa-east-1` | Free | placeholder `<PROJECT_REF>` only | **No** |
| Legacy Ohio | — | — | not used | not touched |

## Hard blockers (hosted)

Nestor **declined Supabase MCP** authentication. Agent also has no Supabase CLI access token and no Cursor-bound app secrets for a project ref. Therefore:

- No `projects list` / `link` / `db push` / Dashboard mutate.
- No claim of remote schema emptiness, Auth settings, Storage, Realtime, or backups.
- Continue all independent documentary + local/CI work; resume hosted stages only after safe custody of project ID + authorized access method.

## Retained baselines (must not weaken)

- 83 migrations byte-for-byte (see repo `docs/r61-infra-inventory.md`).
- Flutter / pgTAP volumes; M83×14; R58×4; J01–J12 evidence on `290f065`.
- Financial CAPTURE open budget **8s**; no timeout↑; no volume↓; no assert weaken.
- Push fail-closed; no Cloud Run / Secret Manager for Push; no F4 E2–E8 resume; no F5; no billing/subscriptions; no Beta publish to real users.
- Freeze branches untouched: `main`, `sct/android-web-windows`, `sct/beta-inapp-only`, `sct/r36f4-preflight`.

## Costs

No paid spend or plan upgrade without explicit Nestor approval. Free-plan limits and any PITR/backup gaps will be documented as blockers, not auto-upgraded.

## Latest tests cited

| Tip | Gate | Result |
|-----|------|--------|
| `afdb389` | 6 workflows / 11 jobs | success |
| `b34d0a9` | 6 workflows / 11 jobs | success (R6.1–R6.11 docs tip) |
| `290f065` | R5 J12 functional | accepted |

## Next / unlock

**Need from Nestor (safe custody, not chat paste):** Supabase access path (CLI token or approved MCP) + confirmed SP project ref. Until then R6.5–R6.12 remote evidence cannot be produced; documentary packages R6.1–R6.11 planning are on branch. CI subscribed on `sct/r5-integrated`.
