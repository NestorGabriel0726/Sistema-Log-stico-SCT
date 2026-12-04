# R3.3 authenticated notification synchronization — implementation candidate

Baseline 8b2bd85 (R3.2 approved). No migration, publication change, new grant,
Push, device registration or notification UI. The client uses the R1/R2
OperationalReadScope (identity, SDK session stamp, environment generation and
authority epoch), the existing private recovering Realtime hub, and the R3.2
SELECT policy and mark-read RPCs. CDC is an invalidation, never row state.

The repository selects only the recipient and selected congregation, scans
immutable UUID keys in bounded requests, and replaces its entire in-memory
snapshot. History pages are immutable chronological slices; unread count covers
the complete result, not just the page. No disk/local fallback or optimistic
mark-read. Repeated signals coalesce; periodic reads reconcile missed changes,
revocations and deletes. During concurrent commits the multi-request snapshot
is eventually consistent; it is not a database-wide repeatable-read transaction.
The bulk RPC uses the newest observed server timestamp from a snapshot of the
same lease. A newer timestamp is not marked. Same-timestamp rows follow the
existing inclusive server cutoff contract. Results after lease retirement are
discarded; public providers strip previous data during errors/reload.

Acceptance: unit tests (including stale read/write, page cap, wrong context,
cutoff, duplicate signals and recovery), existing full SQL/Flutter regression,
and the real isolated SDK integration with two authenticated sessions, concurrent
mark-read, outage, environment switch and logout. Not homologated until the
actual workflows for the exact commit pass.

F1: Flutter CI 163 detected malformed integration source caused by replacement-string expansion of the Dart regex end anchor. Restored the original R2 test body byte-for-byte, apart from the R3.3 invocation, and verified the regex and single main declaration. Revalidation required.

F2: Database 99 passed; Flutter 164 reported unused_element; Realtime 56 passed only the R2/R3.2 controls. Restored the missing R3.3 invocation, added mandatory live acceptance markers (including distinct-account and same-account relogin), disabled periodic polling in the second SDK observer to exercise CDC, and verified the R2 main remains byte-identical after removing the R3.3 invocation. Full revalidation required.
