# R6 offline contract matrix (code + tests → remote expectations)

Synthesized from `docs/permissions.md`, `docs/realtime.md`, `docs/auth-etapa-a-setup.md`, Beta flag, and R5 journey markers. **Not** hosted evidence.

| Domain | Contract | Offline evidence | Hosted must re-prove |
|--------|----------|------------------|----------------------|
| Push | `BetaInAppOnly.pushSuspended=true`; SQL fail-closed migrations 76–78 class | Compile-time + CI Beta markers | Defaults remain fail-closed |
| Auth | Publishable key only; MEMBER invite ≠ finance | R5 J01/J02 on `290f065` | Dashboard SMTP/OAuth/redirects |
| RLS finance | Captains deny; helper receipt read | pgTAP + API smokes in CI | Same with hosted JWTs |
| Storage | Private `payment-receipts` 10MiB MIME allowlist | Migration + J06 markers | Bucket+bytes round trip |
| Realtime | Private channels; no public access flag alone from migration | R2 CI + docs checklist | Dashboard private_only OFF public |
| CAPTURE | 8s / 5001 CI stress | Residual 57014 documented | **Do not** run 5001 on Free |
| Migrations | 83 byte-exact | `tool/r6/verify_migration_integrity.sh` | Remote list=83 |
| Workflows | 6 / 11 jobs on `sct/r5-integrated` | tip `ed571e4` green | N/A |
