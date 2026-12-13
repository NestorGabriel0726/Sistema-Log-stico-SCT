# R6.5 — Homologation environment (planning)

Date: 2026-12-13. Branch: `sct/r5-integrated`. Status: **checklist ready**; **provision/link blocked** (R6-HOST-AUTH).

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
| Project confirmed | Blocked |
| Link / dump / push | Blocked |

## 6. Decision

**R6.5 planning APPROVED.** Execution waits on R6-HOST-AUTH. Advance documentary Auth/RLS/Storage/Realtime runbooks (R6.6–R6.9) without claiming remote completion.
