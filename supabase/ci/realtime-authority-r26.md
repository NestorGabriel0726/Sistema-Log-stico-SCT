# R2.6 — dynamic authority

Baseline 54e6d03, R2.1–R2.5 approved. No changes to server publication,
RLS, RPC grants, schema, hosted instances or role semantics.

Existing 20-second ACL polling now has a single ten-second total
hydration deadline and reconfirms membership/role at the end. Quiet
confirmation retains the last verified grant until completion or
deadline; server RLS and transactional RPC checks apply immediately.
There is no instantaneous cross-device revocation guarantee: the
client notices on successful reconciliation or fails closed on error.
No ACL tables added to Realtime. Existing authenticated RPCs only.

Canonical authority fingerprint includes the current user's own active
assignments, explicit scopes, valid scoped vehicle mapping, true
permissions and independent check-in/out flags. Equivalent polling
preserves the lifetime. Changed or unavailable authority retires old
leases and replaces the existing R2.2 Navigator/MaterialApp boundary,
discarding forms, overlays, receipts and pending client continuations.
An A/B/A change must not resurrect the original authority. The initial
remote scope waits for confirmed identity and authorization. Admin
routes and invitation screen use hydrated membership, not a cached role.
Operations already committed or files exported outside the app cannot
be recalled. Backend rules remain authoritative.

Regression tests cover unchanged authority, revocation and regrant,
whole-request timeout, vehicle reassignment, and closure of a live
receipt with a pending continuation. The disposable two-account SDK
integration exercises the real hydration and scope providers, observes
periodic permission change, verifies financial and receipt denial,
vehicle/flag changes, and membership revocation with unchanged JWT
session. No later stage or R3 work.

CI correction: the default widget-test binding intercepted actual HTTP
with status 400 at auth_signup. The isolated integration harness uses
Flutter's documented overrideHttpClient=false binding, with only local
preferences mocked by a test-only helper. No authentication or network
response is mocked. Two newly introduced brace diagnostics corrected.
