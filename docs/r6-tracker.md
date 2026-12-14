# R6 — Living tracker (Supabase São Paulo prep)

**Branch:** `sct/r5-integrated` only. **No merge** to main/freeze. **No R7–R10.** Beta remains in-app-only (Push/FCM/worker real OFF).

Updated: 2026-12-14 (R6.6–R6.9 sintéticos em São Paulo; fixtures removidas; R6 não homologada).

## Authority

- R5 J12 accepted on functional SHA `290f065`; docs aceite `afdb389`.
- R6 authorized on this branch. **R6 NOT integrally homologated.** ChatGPT accepted the disposable-target corrections and local R6.4 at `876edbb`. Portable custody and the CA fingerprint are recorded; Realtime on that tip failed and the numeric CI counts were not read from logs.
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
| R6.3 Backup/restore | **HOMOLOGADA** pelo operador em 2026-12-14; segunda cópia física pendente antes de dados reais |
| R6.4 Migrations | **Ledger + local rehearsal PASS** (83/83, clean local reset) approved at `876edbb`; hosted prefix **72/83** |
| R6.5 Homologation env | **APLICADA / NÃO HOMOLOGADA** — 83 versões em São Paulo; evidência em [r653-hosted-resume-20261214.md](r653-hosted-resume-20261214.md) |
| R6.6 Auth | **PARCIAL** — login sintético e convites em [r66-r612-synthetic-20261214.md](r66-r612-synthetic-20261214.md); JWT antigo e e-mail real em aberto |
| R6.7 Security/RLS | **AUDITADA** — peek intencional; avisos sem migration nova |
| R6.8 Storage | **PROVA SINTÉTICA** — PNG privado, depois removido |
| R6.9 Realtime in-app-only | **PARCIAL** — push continua desligado; Allow public access do painel não conferido |
| R6.10 Perf/monitoring | **AMOSTRA** — 16 MB no Free; sem carga e sem APM |
| R6.11 Beta prep | **LOCAL** — backend padrão permanece local; sem publicação |
| R6.12 Final homologation | **OPEN** — gates críticos ainda abertos |

## CAPTURE 57014

Investigated: [r6-capture-57014-investigation.md](r6-capture-57014-investigation.md). Docs-tip flake after M82 restore→original RLS warm OPEN; empty `ed571e4` recovered. Residual CI stress; no timeout↑.

## Offline scripts

- `tool/r6/verify_migration_integrity.sh` (PASS this run)
- `tool/r6/local_backup_restore_dryrun.sh` (SKIP without Docker)
- `tool/r6/hosted_apply_checklist.sh` (safe default)
- Markers: `tool/r6/remote_smoke_markers.md`

## Blockers

- **R6-HOST-AUTH** — administrative connector now available for catalog reads; terminal DB password still operator-custody only
- **R6-BACKUP-AUDIT** — disposable-target corrections and local R6.4 accepted at `876edbb`. Portable AES-256 custody verified. Realtime job on that tip failed (57014 recorded on `1918e38`). No hosted apply.
- **R6-COST-*** — auto-backup / PITR / anti-pause need Nestor if required

## Latest tests

| Tip | Result |
|-----|--------|
| `535df42` | Empty retrigger after `deb0b98`. `realtime-transport` failed: warm OPEN 57014 ~8008 ms after M82. Timeout not raised. |
| `533df41` | 11/11 success. Realtime step 17 success; 57014 did not recur. Counts 1518/1075/191 not read (logs 403). |
| `876edbb` | 10/11 success; realtime-transport failed (step 17). |
| `1918e38` | empty retrigger after recorded CAPTURE warm 57014 (~8004 ms). Timeout not raised. |
| `844c208` | 11/11 success (older green tip) |
| `ed571e4` | 11/11 success (empty after 57014 flake) |
| `b34d0a9` | 11/11 success (pre-flake package) |
| `e30c61c` | realtime 57014 flake (docs-only) |
| `290f065` | R5 functional accepted |

## Status line

**São Paulo permanece com 83 versões. A execução `r612-20261214t0559` criou usuários, congregação, evento, passagem, convites e um PNG sintético, e removeu tudo: zero usuários e zero objetos. Push segue desligado. O access token antigo ainda passou depois do logout, o e-mail real de confirmação não foi exercido e o interruptor Allow public access do Realtime não foi lido no painel. R6 não está homologada. Sem R7/F5.**

## Remote preflight update — 2026-12-13

See [remote preflight evidence](r6-remote-preflight-20261213.md): SP active, zero SCT migrations, 83/83 offline blob/size matches, exact counts, no domain records, no hosted SQL writes. That paragraph described the gap before the local proof. The proof and the later catalog correction are in [r63-execution-20261214.md](r63-execution-20261214.md). Hosted apply remains blocked. R6.5–R6.12 pending. No spend.

## R6.3 execution-path decision — 2026-12-13

See section 9 of [backup/restore procedure](r63-backup-restore.md). Public repo + main with no workflows + unverified secrets/protection: no secret-bearing Actions workflow. Trusted operator machine selected, three logical exports and isolated verified restore required. No spend or hosted write; no migration apply, no R7/F5.

## R6.3 local proof — 2026-12-14

Dump `20261214T030319Z` and isolated restore exit 0 are recorded in [r63-execution-20261214.md](r63-execution-20261214.md). ChatGPT accepted the two disposable-target corrections and the local R6.4 rehearsal at `876edbb`. Portable custody is OpenSSL AES-256-CBC with PBKDF2; decrypt exit 0 and the three SHA-256 values matched the manifest before plaintext SQL was removed. DPAPI envelopes remain. No second writable volume. No SSD secure wipe. Hosted apply remains the gate.
