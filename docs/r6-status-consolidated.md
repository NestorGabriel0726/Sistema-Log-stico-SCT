# R6 consolidated status (offline exhaustion) — NOT full homologation

Date: 2026-12-13. Branch: `sct/r5-integrated`.

## HEADs

| Role | SHA |
|------|-----|
| Branch tip (CI green) | `844c2089771e0b9cea7f066ff73263bb9991f882` (11/11) |
| Prior empty retrigger | `ed571e4dffe907633315765d6e5a3dce498c101b` (11/11) |
| R5 functional | `290f065203d1f164b60313da500661ab137e96bd` |
| R5 docs aceite | `afdb389c5d15a3463e000f5277c9e94eaec3f097` |

## Homologated locally / CI / documentary

- R6.1–R6.4 packages + migration hash verify **OK**
- R6.5–R6.11 planning/runbooks + ChatGPT handoff packet
- CAPTURE 57014 investigation (flake class; residual CI stress)
- Operator scripts under `tool/r6/`
- R5 volumes/markers/workflows preserved; Push fail-closed

## Pending remote (handoff-ready)

All hosted R6.3 dump proof, R6.5 apply, R6.6–R6.11 execution → `docs/r6-chatgpt-remote-handoff.md`  
Blocker: **R6-HOST-AUTH** (+ cost blockers for auto-backup/PITR/anti-pause).

## Explicit

**R6 is NOT integrally homologated.** R6.12 incomplete. **Do not start R7 or F5.**
