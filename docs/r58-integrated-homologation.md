# R5.8 / J12 — consolidated integrated homologation

Branch: `sct/r5-integrated` only. No merge to main/freeze. No hosted changes. No F4 E2–E8 close. No R6 start.

## Final evidence tip

| Role | SHA |
|------|-----|
| Final CI tip with full marker matrix | `392aa57b78a04299fece6e344a23e056a77bd750` |
| R5.7 functional harness | `53b4fb234cdc32a2307f0c09baeac637954aec50` |
| Realtime-transport job | `150975085826` (run `49080775399`) |
| Suite | `+3: All tests passed` |
| Jobs | 11/11 success (6/6 workflows) |
| Migrations on tip | 83 |
| Freeze ancestor | `92123da84d9c416977f49c3ab58da4bbc3688475` (intact) |
| Beta in-app ancestor | `9a165e0462cfbb03a59dc161e0d9e366684b3abc` (intact) |

## Phase close SHAs (execution lineage)

| Phase | Journeys | Homologation / close tip | Doc |
|-------|----------|--------------------------|-----|
| R5.1 | planning | documentary | `docs/r5-integrated-audit.md` |
| R5.2 | J01–J02 | `1a1209f4227eb61fe503adeb909ff6b36a5940df` | `docs/r5-2-homologacao-r5-3-candidate.md` |
| R5.3 | J03–J04 (+ M79) | `8e89d83a2942a69bc8b58f7b41f4ee7701532349` | `docs/r53-colo-contextual-*.md` |
| R5.4 | J05–J06 (+ M82/M83) | `5a850fd8e998d3f78c5dcc33aae5a1a4d3719a98` (M83 installed; R5.4 closed in r55 audit) | `docs/r54-financial-receipts-audit.md` / `docs/r55-operational-audit.md` |
| R5.5 | J07–J08 | `e4f1c225e5716a5cce5f173baf7c8aebbf615aa0` | `docs/r55-operational-audit.md` |
| R5.6 | J09 | `9cf6f26509eee2a41a5b5e819142ace68553dc3a` | `docs/r56-operational-audit.md` |
| R5.7 | J10–J11 | `392aa57b78a04299fece6e344a23e056a77bd750` | `docs/r57-operational-audit.md` |
| R5.8 | J12 | this document (consolidation on tip above) | this file |

## Marker matrix on final tip `392aa57` (job 150975085826)

### R57 (J10–J11) — 3/3
1. `PASS: R57 J10 in-app notification concurrent mark-read session isolation and Push fail-closed`
2. `PASS: R57 J10 authorized mutation during outage reconciliation without duplicate retry`
3. `PASS: R57 J11 archive protected delete denial history preservation and cleanup`
- Workflow: `PASS: R57 mandatory J10 J11 resilience archive markers verified`

### R56 (J09) — 3/3 retained
1. `PASS: R56 J09 Dashboard live providers capacity finance SQL parity same event`
2. `PASS: R56 J09 M7 PDF DOCX complete simplified content vs SQL no finance`
3. `PASS: R56 J09 export ACL matrix captain other vehicle revocation before delivery`
- Workflow: `PASS: R56 mandatory J09 Dashboard M7 export ACL markers verified`

### R55 J08 — 3/3 retained
1. `PASS: R55 J08 two vehicle days independent attendance absence CDC SQL Dashboard and finance`
2. `PASS: R55 J08 scoped operation flags deny wrong vehicle stale history and independent reversal`
3. `PASS: R55 J08 original JWT revocation no mutation authorized recovery exact final history and finance`
- Workflow: `PASS: R55 mandatory J08 attendance permission and revocation markers verified`

### R55 J07 — mandatory groups retained
- `PASS: R55 mandatory initial J07 allocation markers verified`
- `PASS: R55 mandatory J07 family relocation and desist markers verified`
- `PASS: R55 mandatory J07 independent last-seat race substitution and collective desist markers verified`

### M83 / historical
- `PASS: R54 M83 mandatory 14 exact ordered SQL HTTP actor parity markers verified`
- `PASS: R54 M83 checked-in migration installed with 82 exact historical files`
- `PASS: R54 legacy LATERAL installed M83 retained exact catalog RLS and history`

### Prior journey gates (same job)
- `PASS: R5.2 mandatory J01 J02 markers verified`
- `PASS: R5.3 mandatory J04 contextual server client seat parity verified`
- `PASS: R5.4 mandatory J05 and J06 initial Storage markers verified`

## Gates not weakened

- CAPTURE / financial opening budget still 8s; no volume↓.
- Push fail-closed (`_betaAssertFailClosedState`); no F4/Push arming in R5.7.
- No M82/M83 historical edits; no migration added for R5.6–R5.8.
- No timeout↑ / security weaken / empty-only homologation.

## Explicit blockers / out of scope (for Nestor audit)

- **Do not merge** `sct/r5-integrated` to main/freeze; freeze `92123da` and Beta `9a165e0` remain reference baselines.
- **F4 external E2–E8** still open; F5 not started.
- **R6–R10** not started (R5.8 explicitly forbids auto-start of R6).
- **Hosted / production / real credentials / billing / Push enablement** remain unauthorized.
- Residual performance risk of CAPTURE 57014 under contention is documented historically; warm-path stabilization held on this tip without raising the gate.
- J12 is evidence consolidation only: Nestor still owns formal business acceptance beyond CI marker proof.

## Decision

R5.1–R5.8 execution on `sct/r5-integrated` is **technically closed** at tip `392aa57` with J01–J11 markers proven in realtime-transport logs and J12 consolidation recorded here. Awaiting Nestor audit / formal aceite; no merge, no R6.

## Residual independent review — candidate, not yet approved

Baseline `b1ee514`: 6/6 workflows, 11/11 jobs; 1516 Flutter, 1075 main pgTAP, 83 migrations, 193 informational findings, 14/14 M83. Prior accepted markers retained. Refs freeze/Beta/F4 intact. No hosted environment accessed.

- J09: original live ACL test rejected generation after revocation, not delivery of bytes already generated. Sheet now rechecks current effective access before delivery, after PDF action dialog and at preview layout callback. Two widget regressions cover simulated same-account permission transition while the dialog is open; prior integrated real JWT revoke and M7 tests remain. Native OS bytes already handed off cannot be recalled. Additional SQL count check for all four bus documents. Remaining field/order oracle review pending.
- J10: prior HTTP lost-response proof preserved; same canonical event now also has actual isolated TCP interruption, authenticated helper observer, coordinator mutation, missed state, recovery, same observer stamp, CDC and channel cleanup. No time budget increased; R2.3 existing proxy and reconnect deadline reused.
- J11: exact receipt metadata and Storage object records compared before/after archive. Does not claim byte download after archive or post-archive export proof; those contracts still need review. Existing financial receipt byte proofs and outer actor cleanup retained.
- F4 local self-test: source shows two legitimate publication points (host supervisor then inner stage_root). Previous forge assertion could race with the second publication because it waited only for first publish; this is a concrete candidate explanation, not proof of the historic interleaving. Wait for both existing holder token barriers within the unchanged polling bound; assert forged fixture readback, exact STAGE_OP_MISMATCH and both stages retained. No change to isolation implementation or rejection requirement.
- Remove the two new lint sources (multi-line if without braces, leading underscore on local function). Expected 191 infos and 1518 Flutter tests; require actual CI evidence. All existing tests and gates preserved. J12 remains OPEN pending residual audit and full CI.
