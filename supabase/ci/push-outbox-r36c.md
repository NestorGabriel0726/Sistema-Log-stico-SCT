# R3.6-C — Transactional outbox candidate

Baseline a0b3d1a (R3.6-B/F1 homologated). Implements only PostgreSQL queue
contracts in private schema sct_push_private, no public RPCs, no changes
to Flutter production, no HTTP, Edge Function, scheduler, credentials,
publication or hosted operation. Local CLI is not accessible here;
migration authored in repository, clean reset/validation in isolated CI.

AFTER INSERT on notifications enqueues one root per canonical occurrence
row, in same transaction; legacy without occurrence_key/congregation_id
excluded, no backfill. R3.2 dedup/authorization unchanged. 15-minute root/job
TTL, one expansion, at most one job per notification/device. ONLY
simulated_verified_bindings, with proof and consent timestamps no later
than notice creation. Real active_bindings remains empty. Jobs contain
opaque identifiers and proof generation/revision, no raw tokens, hashes,
keys, ciphertext, business payload or addresses. transport CHECK is
SIMULATED. Simulation is never acceptance by a real provider.

Root state pending/expanded/suppressed/expired; bounded expand_batch with
SKIP LOCKED; claim max 50 with fresh UUID fence and <=90-second lease.
Recheck canonical R3.2 eligible, unread, nonarchived event (ACCESS eventless),
recipient/environment, verified consent/proof/session and exact device
generation/revision at claim, begin and finish. No fallback or recreation
after expansion. Revoked/expired work is suppressed/expired on maintenance
or claim/start; after start, lost lease/authority produces ambiguous,
never automatic resend. Explicit bounded retry 60..480s and max five
started attempts; classification, jitter and real worker are D.
No locks held across an external action (none exists). Revalidation is a
point-in-time check; later real provider delivery race remains a gate.

Recovery and terminal purge (30 days, bounded, no deletion of notice
history) are manual owner-only functions, no scheduler. Expiry and
revocation evaluated on access, not instant background deletion; no
delivery possible. Queue remains inaccessible to authenticated, anon and
service_role, RLS enabled; D must define scoped worker privilege separately.
Trigger runs with owner privilege solely to enqueue trusted inserted
rows. No exposure through Data API or Realtime.

Acceptance: exact-HEAD full DB/Flutter/Realtime CI, SQL rollback/duplicate/
scope/lease/recovery/expiry/cleanup tests, real multiconnection contention,
actual SDK-driven notification generation and simulated queue checks.
Not homologated until actual results pass.

Acceptance tests: 83 pgTAP assertions, four multiconnection scenarios (atomic rollback, real event mutation rollback, serialized expansion, SKIP LOCKED claim rollback), live SDK mutation followed by simulated expansion/claim and revocation; mandatory marker. No results claimed until CI completes.

Additional negative controls: pending proof cannot expand, invalid batch limits, five-attempt cap, retry past TTL, loss of read authority after simulated start. Live SDK asserts notification did not exist before mutation and exact recipient count increased by one. No real transport or production client change.

F1: Database 114 applied 61 migrations; 985 prior SQL assertions and first 48 of 83 new assertions passed. Suite aborted at role-demotion fixture (CANNOT_MODIFY_OWN_MEMBERSHIP), not an assertion failure: RESET ROLE retained the recipient JWT claims. Clear both claim GUCs and verify auth.uid() is null before owner-only fixture mutation; explicitly restore recipient claims for the subsequent authenticated read. All 83 assertions and production migration unchanged. Flutter 179 passed 1401 tests (179 analyzer findings); Realtime 71 passed all accumulated SDK markers, including R3.6-C. Full exact-HEAD validation required.

F2: Database 115 applied 61 migrations and passed all 1068 pgTAP assertions (including all 83 R3.6-C), plus the 7/7 audit. The multiconnection script stopped on its first in-transaction count: interactive PsqlSession.exec_sync appends a psql echo marker, not a SQL terminator; the SELECT lacked a semicolon and was buffered. Centralize interactive SQL termination, explicit result checking and bounded statement timeout in the R3.6-C script only. No assertions weakened; require UPDATE 1 on the real business mutation. Flutter 180 passed 1401 tests, 179 analyzer findings; Realtime 72 failed before SDK tests at unchanged local tenant administration (raw logs withheld). Full exact-HEAD revalidation required; no hosted or provider changes.
