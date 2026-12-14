# R6.6–R6.9 — Hosted Auth / RLS / Storage / Realtime runbooks

Date: 2026-12-14. Branch: `sct/r5-integrated`. Status: **runbooks ready**; **execution blocked** until explicit hosted release after integral R6.3 sign-off. Do not link or push while preparing these steps.  
References: [auth-etapa-a-setup.md](auth-etapa-a-setup.md), [permissions.md](permissions.md), [realtime.md](realtime.md), [deployment.md](deployment.md), [testing.md](testing.md).

---

## R6.6 Auth

### Dashboard (manual)

1. Confirm email required for production-like Beta.
2. Custom SMTP (Resend/SES/Postmark/SendGrid) — **may incur external cost**; record as blocker if unpaid; do not use Supabase built-in SMTP for real invites (≈2/h).
3. Password policy ≥8–10; leaked-password protection if plan allows.
4. Google OAuth only after GCP client IDs exist — Client Secret only in Dashboard.
5. Redirect allowlist: localhost dev, Android/iOS deep links `com.projeto_nestor.transport_logistics://login-callback/` and `://invite`; HTTPS origin when known.
6. Rate limits reviewed; CAPTCHA optional before open signup.
7. App defines: `SCT_AUTH_MODE=supabase`, `SCT_BACKEND=local` (default), `SUPABASE_URL`, `SUPABASE_ANON_KEY` (publishable only).

### Proofs (synthetic)

- Sign-up → confirm → login → logout → reentry (J01 pattern).
- Invitation accept binds email; wrong email denied.
- Revocation: original JWT cannot mutate (reuse R5 identity markers conceptually).
- No service_role in Flutter.

### Status

Not executed remotely this run.

---

## R6.7 Security / RLS

### After migrations applied

1. Run hosted-safe subset of security expectations: congregation isolation, financial denial for captains, helper receipt read-only, assignment revoke.
2. Prefer existing smoke scripts / pgTAP **only** against disposable or authorized homologation DB — never against Ohio.
3. Check Supabase Advisors (security) and record findings; fix only via new incremental migration if proven.
4. Confirm `security_invoker` views return 0 finance rows for captains.

### Status

Local CI remains authority until remote apply. No remote advisor claim this run.

---

## R6.8 Storage receipts

### Expectation from migrations

- Bucket `payment-receipts`, **private**, 10 MiB, MIME allowlist jpeg/png/webp/pdf.
- Path `<event_id>/<payment_id>/<file>` validated by `try_parse_uuid` / `can_access_receipt_storage_path`.
- Helper: read OK, write denied; captains denied; orphan cleanup on metadata failure.

### Proofs

1. Upload synthetic PNG via authorized coordinator session.
2. Download via helper; digest match.
3. Deny captain/member/external.
4. Confirm DB backup ≠ object backup (R6.3).

### Status

Docs historically: remote bucket **not** created before migrations. After R6.4 apply, re-verify. Not executed this run.

---

## R6.9 Realtime in-app-only

### Hard Beta rules

- `BetaInAppOnly.pushSuspended = true` remains.
- No FCM/Push worker real; no Cloud Run/Secret Manager for Push.
- No F4 E2–E8 resume; no F5.

### Hosted Realtime settings

1. Disable **Allow public access** (private channels only) — migration alone does not flip this flag ([realtime.md](realtime.md)).
2. Confirm publication boundary / `realtime.messages` policy from R2.1 migrations present after apply.
3. Smoke: authenticated private channel admits; anonymous public rejected.
4. In-app notifications path only; outbox/jobs bindings stay fail-closed.

### Status

Not executed remotely this run.

---

## Combined decision

R6.6–R6.9 **documentary runbooks APPROVED**. Remote homologation evidence: **none** until R6-HOST-AUTH clears and R6.5 execute completes. Do not mark these stages green on docs alone.
