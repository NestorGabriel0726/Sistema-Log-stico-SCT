# R6.10–R6.11 — Perf/monitoring and Beta prep (planning)

Date: 2026-12-14. Branch: `sct/r5-integrated`. Hosted metrics unread. Execution stays blocked until explicit hosted release. CAPTURE limit remains 8 seconds.

## R6.10 Perf / monitoring

### Retain (do not weaken)

- Financial CAPTURE / open budget **8s** (warm evidence on `290f065`; not a cold SLA).
- No timeout↑ to mask 57014; no volume↓; no assert weaken.
- R4 volumes (100 / margem / 5001) stay in **CI disposable** only — not Free hosted.

### Hosted monitoring (when live)

| Signal | Free-path |
|--------|-----------|
| DB size vs 500 MB | Dashboard usage |
| Storage vs 1 GB | Dashboard usage |
| Egress vs 5 GB | Dashboard usage |
| Realtime connections | Peak ≤200 |
| Auth errors / rate limits | Auth logs (sanitized) |
| Pause state | Weekly activity check |

No APM purchase. Document residual CAPTURE contention risk from R5 without claiming hosted latency.

### Status

Planning done; remote samples blocked.

## R6.11 Beta prep (in-app-only)

### Allowed

- Controlled builds with dart-defines to SP Auth (publishable key).
- Synthetic multi-user dry run among operators.
- Docs / install notes for Android + Web priorities.

### Forbidden

- Publish Beta to **real users** / real congregation data.
- Billing / subscriptions.
- Push/FCM enablement; Cloud Run Push worker.
- F5; R7 start (distribution mission) until R6.12 closes.
- Merge to main/freeze.

### Exit into R6.12

Requires: R6.5 env live evidence, R6.6–R6.9 executed markers, CI green on checkpoint SHA, consolidated audit report, functional checkpoint SHA recorded — then **stop** (no R7).

### Status

Planning done; no Beta distribution this run.
