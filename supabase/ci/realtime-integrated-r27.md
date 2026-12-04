# R2.7 — integrated Realtime acceptance

Baseline e39751c (R2.1–R2.6 approved). This is an isolated CI test,
not a hosted deployment or R3. No schema, permissions, application
production code, publication or hosted configuration is changed.

The existing end-to-end SDK fixture continues after R2.6 and exercises
three distinct real Auth accounts, with the third behind the established
loopback TCP fault injector. It requires positive initial authorized
projections, then overlapping interruption, competing payment RPCs
against the same remaining passenger-day balance (only one may commit),
allocation/check-in updates, and revocation while the third is offline.
The original JWT must not recover protected financial data or receipts.
Regrant must converge to authoritative totals, retain reversal history,
avoid duplicate payment IDs, and restore operational projections.
Logout must retire the third session's channels and preserve the other
session's live state. Existing Python WebSocket matrix, all previous
SDK scenarios, Flutter suite and database concurrency suite remain
mandatory. Fixture-only SQL establishes synthetic memberships.

Residual boundaries: polling and retry intervals are attempts, not
delivery deadlines; multi-query projections are eventually consistent;
already committed operations and externally exported files cannot be
recalled; production capacity, mobile/browser lifecycle, configuration
and physical device validation remain unproven by CI. Hosted rollout
must be separately authorized; private-only tenant and policy checks
are prerequisites. No public fallback or write replay.

Acceptance requires successful Database, Flutter and Realtime workflows
on the exact branch revision, including the final R2.7 marker. Until
then R2.7 and the consolidated R2 are pending. R3 is not initiated.

Correction after Realtime #48: the competing writes reached 9000 cents,
which intentionally leaves 1000 cents unpaid. The allocation RPC must
reject that state under _assert_allocation_financial_gate. The test now
requires the exact FINANCIAL_COVERAGE_PENDING denial before paying the
remaining 1000, then allocates and checks in while the observer remains
offline and revoked. No financial gate or authorization is relaxed.

Realtime #49 verified the financial gate, paid allocation, live check-in,
revocation and denied reconnect. The final controller signOut call raised
an assertion after successful regrant. The identity provider subscribed to
all LocalAppStore changes; signOut changes that store synchronously before
notifying the controller and calling Auth. Depend on the store notifier
instance instead of its changing state (including the local Auth adapter).
A focused provider regression and explicit SDK/controller logout checks
must pass alongside the existing integrated scenario. The precise assertion
category was not present in #49; the next run classifies only known framework
assertions, without printing raw error text. No security rule changes.
