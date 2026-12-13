# R5.6 — J09 Dashboard / M7 export acceptance plan

Continues the exact authenticated J01–J08 event on `sct/r5-integrated`. Scope only R5.6; no hosted changes, no M82/M83 edits, no CAPTURE/volume/security weaken.

## Candidate

Harness `tool/ci/r56_dashboard_export.dart` (part of the live realtime suite), invoked after J08 on the same actors/event.

Mandatory markers (workflow-gated):

1. `PASS: R56 J09 Dashboard live providers capacity finance SQL parity same event`
2. `PASS: R56 J09 M7 PDF DOCX complete simplified content vs SQL no finance`
3. `PASS: R56 J09 export ACL matrix captain other vehicle revocation before delivery`

## Criteria

- Live `eventAllocations` / financial totals / passengers / vehicles / days / passages consumers; Dashboard capacity and finance vs independent SQL; search/filters/history over that graph.
- Real in-memory PDF/DOCX (complete + simplified); names vs SQL active vehicle-day oracle; no finance leakage; captain same-event other-vehicle export per existing contract.
- Helper without `exportLists`, revoked assistant, member, and external denied; captain revocation before delivery blocks; captain restored for R5.7.

## J09 officially accepted — `9cf6f26509eee2a41a5b5e819142ace68553dc3a`

6/6 workflows and 11/11 jobs on tip `9cf6f26` (realtime-transport job 150966445569). Suite `+3: All tests passed`. Workflow gate `PASS: R56 mandatory J09 Dashboard M7 export ACL markers verified`.

All three R56 markers printed after J08 (3/3) and retained J07 markers. M83 mandatory 14 exact ordered SQL/HTTP actor parity markers verified; M83 checked-in migration installed with 82 exact historical files. CAPTURE warm path held (no restored-original 57014; 8s gate unchanged).

Stabilization path to this tip (no timeout↑ / volume↓):
- `2ad22d3` — CAPTURE warm+ANALYZE + deferred activity sampling (cleared 57014 edge).
- `dcf7508` — live vehicle catalog `containsAll` bus/car (J07 race vehicles).
- `1ef5c16` — PDF Tj/TJ name extraction (M5 unit pattern).
- `35c8899` — allow bus `responsibleName` on car export isolation.
- `9cf6f26` — day label asserted in sanitized filename (M7 header has no day body field); remote departure wired into `generateFromData`.

R5.6 closed. No new migrations; 83 migrations and historical baselines unchanged. Next: R5.7 / J10–J11 on the same canonical event.

## Residual seated-count align — retained on `75f23641ab954e42a36eebeb09cb8d40cded4493`

Nestor `79e44ae` added bus/car `passengerCount` parity vs ACTIVE SQL name lengths. Header `passengerCount` is seated seats (paying Colo included); exempt Colo remain in ACTIVE names and in document body. Tip `432f77a` failed R56 `m7_documents` line 373 after warm OPEN succeeded. Fix `75f2364` keeps the parity gate and name-presence asserts; compares `passengerCount` to live `occupiesSeatForEvent` seated rows. Gates not weakened. Realtime job `151045878285` printed all three R56 markers.
