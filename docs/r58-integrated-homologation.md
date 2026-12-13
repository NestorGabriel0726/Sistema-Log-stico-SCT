# R5.8 / J12 — consolidated integrated homologation

Branch: `sct/r5-integrated` only. No merge to main/freeze. No hosted changes. No F4 E2–E8 close. R6 was **not** auto-started by this R5 closeout; a later separate authorization may start R6 (see [roadmap-beta.md](roadmap-beta.md) / [r6-tracker.md](r6-tracker.md)).

## Final evidence tip

| Role | SHA |
|------|-----|
| Current residual evidence tip | `290f065203d1f164b60313da500661ab137e96bd` |
| Lineage includes | `5db0f16` / `0ac3077` (Nestor M7+archive) → `184753a` (nested-tr strip) → `290f065` (structural OOXML) |
| Prior seated-count tip | `75f23641ab954e42a36eebeb09cb8d40cded4493` (historical) |
| Prior J12 consolidation tip | `392aa57b78a04299fece6e344a23e056a77bd750` (historical) |
| R5.7 functional harness | `53b4fb234cdc32a2307f0c09baeac637954aec50` |
| Realtime-transport job (current) | `151057292523` (run `49106753864`) |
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

## Marker matrix on residual tip `290f065` (job 151057292523)

### R58 (Nestor residual, full set) — 4/4
1. `PASS: R58 J09 M7 exact primary rows SQL occupancy stop order and private document projection`
2. `PASS: R58 J10 canonical event actual TCP interruption authenticated reconciliation CDC and channel cleanup`
3. `PASS: R58 J11 archive retains exact receipt metadata and Storage object records`
4. `PASS: R58 J11 historical receipt bytes ACL and authorized archived data export`
- Workflow gate: `PASS: R57 mandatory J10 J11 resilience archive markers verified` (loop includes all four R58 markers).

### R57 (J10–J11) — 3/3 retained
1. `PASS: R57 J10 in-app notification concurrent mark-read session isolation and Push fail-closed`
2. `PASS: R57 J10 authorized mutation during outage reconciliation without duplicate retry`
3. `PASS: R57 J11 archive protected delete denial history preservation and cleanup`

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

### M83 / CAPTURE (same job)
- M82 installed CAPTURE `elapsed_ms=787`; warm OPEN `R54_ROOT_ORIGINAL_WARM elapsed_ms=3869` (no 57014).
- CAPTURE 8s and R5.2 3m budgets unchanged.

### Prior journey gates (same job)
- `PASS: R5.2 mandatory J01 J02 markers verified`
- `PASS: R5.3 mandatory J04 contextual server client seat parity verified`
- `PASS: R5.4 mandatory J05 and J06 initial Storage markers verified`

### Historical tips
- `75f2364` (job 151045878285): seated-count align + earlier R58 J10/J11 only — historical.
- `392aa57` (job 150975085826): prior J12 consolidation without Nestor residual R58 — historical.

## Gates not weakened

- CAPTURE / financial opening budget still 8s; no volume↓.
- Push fail-closed (`_betaAssertFailClosedState`); no F4/Push arming in R5.7.
- No M82/M83 historical edits; no migration added for R5.6–R5.8.
- No timeout↑ / security weaken / empty-only homologation.
- Tip `75f2364` seated-count fix: Nestor’s bus/car `passengerCount` parity gates kept; compare to live **seated** rows (`occupiesSeatForEvent`), not all ACTIVE names. Name-presence still asserts full ACTIVE SQL lists (exempt Colo included). Does not drop or relax M7 content/ACL gates.

## Explicit blockers / out of scope (for Nestor audit)

- **Do not merge** `sct/r5-integrated` to main/freeze; freeze `92123da` and Beta `9a165e0` remain reference baselines.
- **F4 external E2–E8** still open; F5 not started.
- **R6–R10** were not started by R5.8 (auto-start forbidden). R6 may proceed only under separate explicit authorization recorded in the roadmap/tracker.
- **Hosted / production / real credentials / billing / Push enablement** remain unauthorized.
- Residual performance risk of CAPTURE 57014 under contention is documented historically; warm-path stabilization held on this tip without raising the gate.
- Technical acceptance is limited to the authorized local R5 scope. Real-pilot/business acceptance and production authorization remain separate.

## Decision

R5.1–R5.8 marker proof on `sct/r5-integrated` is green at residual tip `290f065203d1f164b60313da500661ab137e96bd` (J07/J08/R56/R57 retained + Nestor R58 M7/DOCX/TCP/archive set). Lineage includes `184753a` nested-tr fix and Nestor `5db0f16`/`0ac3077`/`290f065`. **J12 technical acceptance APPROVED; R5 officially homologated in the authorized local Beta in-app-only scope on 2026-12-13. No merge, no R6, no F5.**

## Residual independent review — CI green on `290f065`, technical acceptance approved

Baseline residual tip `290f065`: 6/6 workflows, 11/11 jobs; realtime job `151057292523`; suite `+3: All tests passed`; 83 migrations; freeze `92123da` and Beta `9a165e0` ancestors intact. No hosted environment accessed.

Ancestry confirmed: `5db0f16` → `0ac3077` → `184753a` → `290f065`. Nestor replaced regex strip with structural direct-child OOXML parse (no dropping malformed primary rows) while keeping gates; IDA/VOLTA blank-cell asserts added.

- J09: delivery-authority, M7 content/ACL, seated↔SQL occupancy, structural primary rows/stop order/private docs — all printed on `290f065`.
- J10: HTTP lost-response + TCP interruption markers printed.
- J11: receipt metadata/Storage + historical bytes ACL/archived export markers printed.
- F4 E2–E8 external still open; F5 not started.
- J12: residual marker proof green on this tip; technical acceptance approved by the authorized final review. Real pilot and business acceptance remain separate.

## Residual closure candidate — independent audit after 86caf78

Prior `175d6cc` Flutter job 151037652955: 1518 passed, 191 infos, both PDF delivery regressions passed; Database job 151037892978: 1075 main pgTAP, F4 lifecycle barrier passed. Realtime job 151037675881 failed 57014 on restored original warm (fixed 8s). Subsequent `75f2364` six workflows green; actual R58 TCP/receipt markers on 151045878285. Preserve subsequent commits, no reset or merge.

New candidate: compare seated counts to independent SQL capacity view; assert exact DOCX primary rows, document columns, row numbering, stop order/identity and private document omission in simplified PDF/DOCX. M3 sorter tests (multi-stop/accents/unknown stop), M5 PDF, M6 DOCX and M71 header contracts remain unchanged and required in full Flutter suite; fixture has limited stop diversity, not a replacement for those tests.

J11: after archive, read original J06 receipt through coordinator/helper and compare exact bytes, deny all four nonfinancial roles with real SDK, read archived event explicitly through current historical repository contract, generate authorized DOCX from freshly fetched historical data (not a claim about UI navigation or native delivery), check financial/allocation invariance. Normal operational event lookup still hides archived event. Two additional mandatory markers. No timeouts, migrations, production changes, dependency or permission changes. At that candidate checkpoint R5 was open pending CI and audit; superseded by the final acceptance below. No R6/F5.

### R58 OOXML structural inspection correction

On `0ac3077`, Realtime #389 job 151052417178 reached J09 and failed at line 477 (primary full DOCX names versus SQL); all three J08 markers and the 25,013-row / 251-page warm path passed. Generator source confirms nested 1x1 checkbox tables for IDA/VOLTA; regex row extraction included nested row boundaries. Replace the fixture extractor with the already locked transitive XML parser, using direct body-table rows and direct cells only. Keep exact names, counts, order, seven/four-column checks, document/privacy checks and both final R58 gates; additionally require empty IDA/VOLTA cells. No production generator or dependency lock change. Database #430 job 151052422736 passed 1075 pgTAP, M82/M83 hashes and F4 lifecycle proof; remaining Windows, Android, Keystore and Firebase jobs passed. At that checkpoint the candidate was pending CI; superseded by the final acceptance below.

Concurrent commit `184753a` independently corrected nested table extraction with regex and column-count filtering. Preserve it in linear ancestry; replace only the extraction with structural direct-child validation (no filtering malformed primary rows). The initial candidate ref update was rejected by the expected-HEAD guard; no history was overwritten.

Homologated on tip `290f065` (job 151057292523): full R58 M7/DOCX + archive evidence markers printed; 11/11 green. Final technical acceptance recorded below; no merge.

## Final J12 technical acceptance — 2026-12-13

**APPROVED — R5.1 through R5.8 closed in the local integrated Beta in-app-only scope.** Authorized final audit: all six workflows and eleven jobs on functional SHA `290f065203d1f164b60313da500661ab137e96bd` succeeded. The five previously verified jobs were not re-run or re-read. Final six jobs verified directly, including logs and mandatory markers:

| Evidence | Job / run | Result |
|---|---|---|
| Flutter | 151057049188 / 49106753883 | 1518 passed; 191 analyzer findings; both post-generation PDF revocation regressions pass |
| Android | 151057049548 / 49106753883 | exact Gradle cache, debug APK, no external credentials |
| Android Keystore | 151057049457 / 49106753900 | INSTRUMENTATION_CODE=-1, SCT_AM_EXIT=0, unchanged F3 verifier |
| Firebase | 151057067882 / 49106753946 | exact cache, debug/release offline manifest gates |
| Database | 151057162534 / 49106754022 | 46 files, 1075 main pgTAP; historical hashes, incremental/reset/rollback, F4 lifecycle gate |
| Realtime | 151057292523 / 49106753864 | +3 all passed, J01–J11 and mandatory marker loops; R58 4/4, J07 11/11, J08 3/3, M83 14/14 |

All 83 migration paths and Git blob IDs identical to baseline `b1ee514`, as checked in the preceding review. M82 SHA-256 `16ed9b5adf72e2f7c13c5baf50533229b295490e19d5584118a5a1c771222922`; M83 `7a335834a3e34a7a74795d8b985c8093440d40f4cad393dc96d83c91588b5256`; M83 clean-reset view `22582739c31b6c9dc39c3256f89d80fb1a7819265d2d2b11ba043b87c7f93ebd`. M83 all 14 SQL/HTTP actor markers have same_ids=true, same_order=true, columns=12, differing_columns={}. Full LATERAL equivalence 7621 rows; R44B2 exact digest 8437 rows; R42C2B 5205 payments, 6026 allocations, 14852 rows/149 pages; root volume 5001 of each identity/links/passengers/days/totals, 25013 rows/251 pages. M82 capture 787 ms; historical warm 3869 ms (not cold-SLA evidence); R44B2 margin 1205 roots, 1206 payments, 1205 destinations, 12050000 expected, 1205000 received, 300 voided cents, 2115 ms total. No reduced volume or increased deadline. J07 exact 13 historical/five active allocation marker retained.

J09 direct-child OOXML parser, exact primary rows and seven/four-column assertions, blank IDA/VOLTA, SQL occupancy/order and private document projection passed; J10 canonical event TCP interruption/recovery/CDC/cleanup passed; J11 receipt graph and original historical bytes with role denials, authorized archive export through explicit repository reads passed. Existing in-app notification/role gates retained; this is not a claim of exhaustive possible UI/native delivery or notification combinations. F4 local lifecycle proof passed; E2–E8 external obligations remain open. Residual 57014 contention risk documented; no cold latency guarantee. No actual hosted/pilot evidence claimed.

Concurrent documentary commit `880ee668048d205359c04e1e9108cffb558022a1` preserved; comparison against approved functional tip contains only documentation. Final acceptance commit is documentation-only, not a new functional evidence SHA. Freeze/Beta/F4 branches and main unchanged; no merge, deployment, billing, real credentials, Push enablement, or F5 at R5 closeout. R6 may start only upon separate explicit authorization (recorded 13/12/2026 in roadmap + [r6-tracker.md](r6-tracker.md); R6.1 inventory in [r61-infra-inventory.md](r61-infra-inventory.md)).
