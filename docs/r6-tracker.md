# R6 — Living tracker (Supabase São Paulo prep)

**Branch:** `sct/r5-integrated` only. **No merge** to main/freeze. **No R7–R10.** Beta remains in-app-only (Push/FCM/worker real OFF).

Updated: 2026-12-14 (R6.3 Windows attempt; dump/restore still OPEN).

## Authority

- R5 J12 accepted on functional SHA `290f065`; docs aceite `afdb389`.
- R6 authorized on this branch. **R6 NOT integrally homologated** while remote stages pending (`R6-BACKUP-PROOF`).
- ChatGPT remote packet: [r6-chatgpt-remote-handoff.md](r6-chatgpt-remote-handoff.md).

## HEADs and ancestry

| Role | Value |
|------|-------|
| Tip (last CI green) | `844c2089771e0b9cea7f066ff73263bb9991f882` (11/11; offline exhaustion) |
| R5 functional | `290f065203d1f164b60313da500661ab137e96bd` |
| R5 docs aceite | `afdb389c5d15a3463e000f5277c9e94eaec3f097` |
| Freeze / Beta ancestors | `92123da` / `9a165e0` OK |

## Stage board

| Stage | Status |
|-------|--------|
| R6.1 Inventory | **Local/doc DONE** — [r61-infra-inventory.md](r61-infra-inventory.md) |
| R6.2 Sizing | **Doc DONE** — [r62-sizing.md](r62-sizing.md) |
| R6.3 Backup/restore | **OPEN** — ledger 83/83 PASS; dump/restore **não executados** ([r63-execution-20261214.md](r63-execution-20261214.md)) |
| R6.4 Migrations | **Ledger verify PASS**; hosted apply **PENDING** |
| R6.5 Homologation env | Plan DONE; exec **PENDING** handoff |
| R6.6 Auth | Runbook DONE; exec **PENDING** |
| R6.7 Security/RLS | Runbook DONE; exec **PENDING** |
| R6.8 Storage | Runbook DONE; exec **PENDING** |
| R6.9 Realtime in-app-only | Runbook DONE; exec **PENDING** |
| R6.10 Perf/monitoring | Plan DONE; samples **PENDING** |
| R6.11 Beta prep | Plan DONE; no real-user publish |
| R6.12 Final homologation | **OPEN** — not complete |

## CAPTURE 57014

Investigated: [r6-capture-57014-investigation.md](r6-capture-57014-investigation.md). Docs-tip flake after M82 restore→original RLS warm OPEN; empty `ed571e4` recovered. Residual CI stress; no timeout↑.

## Offline scripts

- `tool/r6/verify_migration_integrity.sh` (PASS this run)
- `tool/r6/local_backup_restore_dryrun.sh` (SKIP without Docker)
- `tool/r6/hosted_apply_checklist.sh` (safe default)
- Markers: `tool/r6/remote_smoke_markers.md`

## Blockers

- **R6-HOST-AUTH** — administrative connector now available for catalog reads; terminal DB password still operator-custody only
- **R6-BACKUP-PROOF** — three logical dumps + isolated restore not yet produced
- **R6-COST-*** — auto-backup / PITR / anti-pause need Nestor if required

## Latest tests

| Tip | Result |
|-----|--------|
| `844c208` | 11/11 success (current tip) |
| `ed571e4` | 11/11 success (empty after 57014 flake) |
| `b34d0a9` | 11/11 success (pre-flake package) |
| `e30c61c` | realtime 57014 flake (docs-only) |
| `290f065` | R5 functional accepted |

## Status line

**Tip `844c208` 11/11. Local/documentary R6 exhausted. SP ACTIVE_HEALTHY; remote read-only preflight completed. Backup/restore proof blocks apply. R6 not fully homologated. No R7/F5. Hold.**

## Remote preflight update — 2026-12-13

See [remote preflight evidence](r6-remote-preflight-20261213.md): SP active, zero SCT migrations, 83/83 offline blob/size matches, exact counts, no domain records, no hosted SQL writes. R6.3 still blocked by missing dump/restore capability and credentials in execution environment; R6.4 remote empty-prefix check passes, compatibility/apply not proven. R6.5–R6.12 pending. No spend.

## R6.3 execution-path decision — 2026-12-13

See section 9 of [backup/restore procedure](r63-backup-restore.md). Public repo + main with no workflows + unverified secrets/protection: no secret-bearing Actions workflow. Trusted operator machine selected, three logical exports and isolated verified restore required. R6-BACKUP-TOOLING / R6-BACKUP-PROOF remain OPEN. No spend or hosted write; no migration apply, no R7/F5.
