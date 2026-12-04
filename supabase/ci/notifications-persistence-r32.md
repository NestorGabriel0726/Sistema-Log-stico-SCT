# R3.2 notification persistence — implementation candidate

Baseline: 43c368b. No hosted operation, Push, Flutter notification UI or
publication expansion. Legacy rows without provenance are retained but
hidden. New rows require explicit environment and occurrence. Authenticated
clients have SELECT only and two narrowly scoped mark-read RPCs.
Internal schema is not exposed through PostgREST. All text is fixed and
generic; no audit JSON or passenger, payment, device or document details
are copied. Active membership is checked on generation and read; scope
is resolved from the canonical assignment tables and historical fallback,
never operational staff designations. Captain vehicle alerts require a
current explicit authorized vehicle. Generic access notices are eventless,
visible only to the affected active member. Legacy captain vehicle alerts
are conservatively omitted absent explicit vehicle assignments.
Audit log triggers consume a closed action allowlist and deduplicate by
audit occurrence and recipient. Each distinct audit occurrence is an
individual notice, including constituent effects of compound operations.
Access changes coalesce within a transaction per assignment/type; a
vehicle-set replacement is treated as an access change command even if
the final set is identical. Event edits coalesce per event/transaction.
No new cancellation transition is invented. No individual check-in/out
notifications. Direct privileged maintenance without a JWT does not emit.
The existing event and vehicle mutation contracts are unchanged.
The two mark-read RPCs use current authorization and explicit environment;
bulk marking uses a supplied nonfuture cutoff. Physical retention and
device ownership lifecycle are separate later work.
Acceptance requires full pgTAP, concurrency, Flutter and real Realtime
CI, including positive and negative recipient checks. Not homologated
until actual logs pass. Migration authored in repository because local
Supabase CLI is unavailable; validate clean reset in isolated CI.
