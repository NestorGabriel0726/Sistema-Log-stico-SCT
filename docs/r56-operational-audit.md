# R5.6 — J09 Dashboard / M7 export acceptance plan

Continues the exact authenticated J01–J08 event on `sct/r5-integrated`. Scope only R5.6; no hosted changes, no M82/M83 edits, no CAPTURE/volume/security weaken.

## Candidate

Harness `tool/ci/r56_dashboard_export.dart` (part of the live realtime suite), invoked after J08 on the same actors/event.

Mandatory markers (workflow-gated):

1. `PASS: R56 J09 Dashboard live providers capacity finance SQL parity same event`
2. `PASS: R56 J09 M7 PDF DOCX complete simplified content vs SQL no finance`
3. `PASS: R56 J09 export ACL matrix captain other vehicle revocation before delivery`

## Criteria (not yet homologated)

- Live `eventAllocations` / financial totals / passengers / vehicles / days / passages consumers; Dashboard capacity and finance vs independent SQL; search/filters/history over that graph.
- Real in-memory PDF/DOCX (complete + simplified); names vs SQL active vehicle-day oracle; no finance leakage; captain same-event other-vehicle export per existing contract.
- Helper without `exportLists`, revoked assistant, member, and external denied; captain revocation before delivery blocks; captain restored for R5.7.

## Status

Candidate only until realtime-transport logs show all three markers with prior J07/J08/M83 gates intact and 6/6 · 11/11 on the functional tip.
