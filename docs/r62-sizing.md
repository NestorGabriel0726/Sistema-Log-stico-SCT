# R6.2 — Sizing (Free plan vs Beta / pilot)

Date: 2026-12-13. Branch: `sct/r5-integrated`. Status: **documentary sizing complete**. No paid upgrade requested. Hosted usage unread (blocker R6-HOST-AUTH).

Sources (public, 2026-12-13): [Supabase pricing](https://supabase.com/pricing), [billing-on-supabase](https://supabase.com/docs/guides/platform/billing-on-supabase), [backups](https://supabase.com/docs/guides/platform/backups), [free-plan backups FAQ](https://supabase.com/kb/faqs/platform/free-plan-backups). SCT baselines: [roadmap-beta.md](roadmap-beta.md), [r61-infra-inventory.md](r61-infra-inventory.md), R4/R5 volume evidence on functional tip `290f065`.

## 1. Demand profiles

| Profile | Users | Passengers / data | Where it runs |
|---------|------:|-------------------|---------------|
| Beta / R6–R7 controlled | ≤5 (incl. admin) | synthetic small event; not full 100 yet | Hosted SP Free (intended) |
| Pilot reference (R9) | ≤5 | ~100 passengers | Hosted after R8 |
| R8 simulation | multi-user synthetic | ~100 passengers full op | authorized env |
| Local CI stress (R4/R5) | harness | 100 / margem / **5001** roots, 25013 rows | **Disposable local only** — not a Free-plan hosted load |

Do **not** load 5001-root capture volumes onto Free hosted. Preserve those gates in CI only.

## 2. Free plan quotas (organization / project)

| Quota | Free inclusion | SCT Beta fit (≤5 users, synthetic) | Notes |
|-------|----------------|------------------------------------|-------|
| Active free projects | 2 across Owner/Admin orgs | Need SP (+ possible Ohio legacy) | Confirm count before create; paused do not count |
| Database size | **500 MB** / project | Schema + small synthetic OK | Monitor after migrations; 5001-scale **out of band** |
| Shared compute | Shared CPU · 500 MB RAM | Acceptable for Beta prep | No SLA; cold starts / pause risk |
| Egress | **5 GB** (+ 5 GB cached Storage) | Low for ≤5 clients | Receipt downloads + Realtime consume egress |
| File Storage | **1 GB** | Receipts ≤10 MB each; client aim ~1–2 MB | ~500–1000 compressed images theoretical; stay well under |
| MAU | 50,000 | Trivial for ≤5 | |
| Realtime messages | 2,000,000 / mo | Fine for in-app CDC | Push OFF → no FCM fan-out |
| Realtime peak connections | **200** | ≤5 sessions + spare | |
| Edge Function invocations | 500,000 | Push worker real OFF — unused for Beta | |
| Automatic daily backups | **Not included** | See R6.3 | Manual `db dump` required |
| PITR | **Not on Free**; paid add-on ~USD 100/mo (7d) | **Cost blocker** — needs Nestor approval | |
| Pausing | After **1 week inactivity** | **Operational risk** for idle homologation | Keep activity or accept pause; Pro removes pause |

## 3. Fit verdict

| Question | Verdict |
|----------|---------|
| Can Beta in-app-only homologation stay on Free without upgrade? | **Yes, for size/MAU/Realtime peak**, if synthetic data stays small and Storage receipts stay compressed. |
| Is Free enough for automatic backup / PITR / no-pause? | **No.** Automatic backups and PITR require paid plan/add-on. Inactivity pause is Free-only risk. |
| Should we upgrade now? | **No** — hard constraint: no paid spend without explicit Nestor approval. Document blockers below. |
| Where do 5001 / CAPTURE 8s proofs live? | **CI local disposable only**; not hosted Free. |

## 4. Cost blockers (do not purchase)

| ID | Need | Why | Approx public cost gate |
|----|------|-----|-------------------------|
| R6-COST-BACKUP-AUTO | Automatic daily backups | Free has none | Pro org subscription (see pricing page) |
| R6-COST-PITR | Point-in-time recovery | Not on Free; add-on on paid | ~USD 100/mo for 7-day retention |
| R6-COST-PAUSE | Avoid 1-week pause | Free pauses idle projects | Paid plan |
| R6-COST-COMPUTE | Dedicated larger compute | Only if Free RAM/CPU proven insufficient | Compute add-on (paid org) |

Until Nestor approves a specific spend, R6.3 uses **manual dump + off-site custody** and accepts Free pause risk for non-prod homologation.

## 5. Homologation env sizing rules (R6.5 input)

1. Confirm project ID before mutate; prefer existing SP Free project if still empty.
2. Apply only versioned 83 migrations when authorized; no Ohio touch.
3. Seed **synthetic** congregations/events only; no real PII.
4. Cap Storage objects; compress client-side; never run R4 5001 loaders remotely.
5. Keep Auth MAU and Realtime well under Free caps; Push remains fail-closed.
6. Schedule periodic CLI dumps (R6.3) if project stays Free.

## 6. R6.2 decision

**R6.2 documentary sizing APPROVED for technical advance to R6.3.** Free plan is adequate for controlled Beta **capacity** assumptions; backup/pause/PITR gaps are explicit cost blockers, not silent upgrades. No hosted mutate. No timeout/volume/assert change.
