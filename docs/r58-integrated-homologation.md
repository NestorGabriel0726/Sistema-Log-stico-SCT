# R5.8 / J12 — consolidated integrated homologation

Branch: `sct/r5-integrated` only. No merge to main/freeze. No hosted changes. No F4 E2–E8 close. No R6 start.

## Final evidence tip

| Role | SHA |
|------|-----|
| Residual CI tip (Nestor R58 + seated-count) | `75f23641ab954e42a36eebeb09cb8d40cded4493` |
| Prior J12 consolidation tip | `392aa57b78a04299fece6e344a23e056a77bd750` (historical) |
| R5.7 functional harness | `53b4fb234cdc32a2307f0c09baeac637954aec50` |
| Realtime-transport job (residual) | `151045878285` (run `49103228534`) |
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

## Marker matrix on residual tip `75f2364` (job 151045878285)

### R58 (Nestor `79e44ae` / `175d6cc`) — 2/2
1. `PASS: R58 J10 canonical event actual TCP interruption authenticated reconciliation CDC and channel cleanup`
2. `PASS: R58 J11 archive retains exact receipt metadata and Storage object records`
- Workflow loop includes both R58 markers under `PASS: R57 mandatory J10 J11 resilience archive markers verified` (175d6cc continues the `do` correctly).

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
- M82 installed CAPTURE `elapsed_ms=1119`; warm OPEN `R54_ROOT_ORIGINAL_WARM elapsed_ms=5938` (no 57014).
- CAPTURE 8s and R5.2 3m budgets unchanged.

### Prior journey gates (same job)
- `PASS: R5.2 mandatory J01 J02 markers verified`
- `PASS: R5.3 mandatory J04 contextual server client seat parity verified`
- `PASS: R5.4 mandatory J05 and J06 initial Storage markers verified`

### Historical J12 tip `392aa57` (job 150975085826)
Prior consolidation without Nestor residual R58 markers; retained for lineage only.

## Gates not weakened

- CAPTURE / financial opening budget still 8s; no volume↓.
- Push fail-closed (`_betaAssertFailClosedState`); no F4/Push arming in R5.7.
- No M82/M83 historical edits; no migration added for R5.6–R5.8.
- No timeout↑ / security weaken / empty-only homologation.
- Tip `75f2364` seated-count fix: Nestor’s bus/car `passengerCount` parity gates kept; compare to live **seated** rows (`occupiesSeatForEvent`), not all ACTIVE names. Name-presence still asserts full ACTIVE SQL lists (exempt Colo included). Does not drop or relax M7 content/ACL gates.

## Explicit blockers / out of scope (for Nestor audit)

- **Do not merge** `sct/r5-integrated` to main/freeze; freeze `92123da` and Beta `9a165e0` remain reference baselines.
- **F4 external E2–E8** still open; F5 not started.
- **R6–R10** not started (R5.8 explicitly forbids auto-start of R6).
- **Hosted / production / real credentials / billing / Push enablement** remain unauthorized.
- Residual performance risk of CAPTURE 57014 under contention is documented historically; warm-path stabilization held on this tip without raising the gate.
- J12 is evidence consolidation only: Nestor still owns formal business acceptance beyond CI marker proof.

## Decision

R5.1–R5.8 execution on `sct/r5-integrated` is **technically closed** for marker proof at residual tip `75f23641ab954e42a36eebeb09cb8d40cded4493` (J01–J11 retained + Nestor R58 J10/J11 markers). Prior consolidation tip `392aa57` remains historical lineage. **Hold for Nestor audit / formal aceite; no merge, no R6, no F5.**

## Residual independent review — CI green on `75f2364`, awaiting Nestor aceite

Baseline residual tip `75f2364`: 6/6 workflows, 11/11 jobs; realtime job `151045878285`; suite `+3: All tests passed`; 83 migrations; freeze `92123da` and Beta `9a165e0` ancestors intact. No hosted environment accessed.

Nestor residual commits preserved intact: `79e44ae` (export delivery authority recheck, R58 TCP/receipt harness, F4 self-test wait, R56 count gate, lint), `175d6cc` (R58 marker `do` loop continue). Empty retrigger `432f77a` failed on R56 seated vs ACTIVE-name mismatch (not CAPTURE); fix `75f2364` aligned count to seated contract without removing the gate.

- J09: delivery-authority recheck + widget regressions retained; M7 name/ACL/content gates retained; `passengerCount` parity now seated↔seated (exempt Colo still required in name lists). Remaining field/order oracle review pending Nestor.
- J10: HTTP lost-response + actual TCP interruption markers both printed on `75f2364`.
- J11: archive receipt metadata/Storage object marker printed on `75f2364`; byte-download / post-archive export contracts still need Nestor review.
- F4 local self-test: dual publication wait retained from `79e44ae`; F4 E2–E8 external still open; F5 not started.
- J12: residual marker proof green; formal business acceptance remains Nestor-owned.

## Residual closure candidate — independent audit after 86caf78

Prior `175d6cc` Flutter job 151037652955: 1518 passed, 191 infos, both PDF delivery regressions passed; Database job 151037892978: 1075 main pgTAP, F4 lifecycle barrier passed. Realtime job 151037675881 failed 57014 on restored original warm (fixed 8s). Subsequent `75f2364` six workflows green; actual R58 TCP/receipt markers on 151045878285. Preserve subsequent commits, no reset or merge.

New candidate: compare seated counts to independent SQL capacity view; assert exact DOCX primary rows, document columns, row numbering, stop order/identity and private document omission in simplified PDF/DOCX. M3 sorter tests (multi-stop/accents/unknown stop), M5 PDF, M6 DOCX and M71 header contracts remain unchanged and required in full Flutter suite; fixture has limited stop diversity, not a replacement for those tests.

J11: after archive, read original J06 receipt through coordinator/helper and compare exact bytes, deny all four nonfinancial roles with real SDK, read archived event explicitly through current historical repository contract, generate authorized DOCX from freshly fetched historical data (not a claim about UI navigation or native delivery), check financial/allocation invariance. Normal operational event lookup still hides archived event. Two additional mandatory markers. No timeouts, migrations, production changes, dependency or permission changes. R5 still open pending actual CI and audit. No R6/F5.

### R58 OOXML structural inspection correction

On `0ac3077`, Realtime #389 job 151052417178 reached J09 and failed at line 477 (primary full DOCX names versus SQL); all three J08 markers and the 25,013-row / 251-page warm path passed. Generator source confirms nested 1x1 checkbox tables for IDA/VOLTA; regex row extraction included nested row boundaries. Replace the fixture extractor with the already locked transitive XML parser, using direct body-table rows and direct cells only. Keep exact names, counts, order, seven/four-column checks, document/privacy checks and both final R58 gates; additionally require empty IDA/VOLTA cells. No production generator or dependency lock change. Database #430 job 151052422736 passed 1075 pgTAP, M82/M83 hashes and F4 lifecycle proof; remaining Windows, Android, Keystore and Firebase jobs passed. Candidate remains pending CI, not homologated.

Concurrent commit `184753a` independently corrected nested table extraction with regex and column-count filtering. Preserve it in linear ancestry; replace only the extraction with structural direct-child validation (no filtering malformed primary rows). The initial candidate ref update was rejected by the expected-HEAD guard; no history was overwritten.
