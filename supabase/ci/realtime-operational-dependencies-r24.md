# R2.4 — Operational dependency synchronization

Baseline: 23af225, R2.1/R2.2/R2.3 homologated. This increment covers
event catalog/detail, event days, vehicles/stops/departures, passengers
and day links, allocation/history/relocation/withdrawal/substitution,
and check-in/check-out. R2.5 financial projections and receipt sync
remain excluded.

The explicit operational dependency plans use only existing published
tables. Event-day reads no longer depend on event date-range comparisons;
independent day edits refresh through their own authenticated stream.
Vehicle schedules use the existing parent-touch trigger, plus SELECT.
Unpublished passenger_days and passage_passengers and projection views
are read through the existing authenticated APIs, not subscribed to.
DELETEs and unpublished changes without parent notifications are
reconciled on the existing ten-second periodic read attempt. No finance
or notification channels added to the operational plans.

The FutureProvider contracts for event detail/days remain intact; their
remote sources stream initial reads, CDC-triggered reads and periodic
reconciliation. Unchanged data is suppressed, but the same data after
a failure must be emitted to recover the error state. Manual UI refresh
invalidates the relevant source as well as its bridge. The R2.2 lease
and R2.3 recovery are used for every new source. Separate projections
are eventually consistent, not an atomic multi-table snapshot; server
RPCs and RLS remain authoritative. No timing guarantee, no local fallback.

The CI integration uses real distinct Auth accounts and continuous
Riverpod subscriptions. SQL creates synthetic fixtures and changes
isolated event/day/stop rows; existing authorized RPCs perform schedule
insert/clear, passenger creation/day replacement, allocation, relocation,
outbound/return/revert, substitution and withdrawal. A selected-environment
switch rejects the old event and its operational projections. Payment
setup only supplies legitimate synthetic passengers; financial projection
validation is R2.5. No migrations or hosted operations. R2.5/R3 not started.

CI correction: repaired the generated live-test source and two malformed
manual refresh calls identified by static analysis. Negative assertions
require an actual error after scope switch, and check-in reversion requires
a successful snapshot without the deleted record (not an error or loading).
