# R3.5 device registry — implementation candidate

Baseline 1f57d75. The initial schema contains notification_devices with
user_id, fcm_token, platform, updated_at and a broad own-row FOR ALL policy.
It has no environment/session provenance. The existing Edge Function is
only a stub; no dispatch, SDK, webhook, provider credentials or deployment
is added. Legacy rows remain inert (all client/service grants revoked), are
not migrated as trusted registrations and must never be used for delivery.

Private bindings: one logical device per actual Auth session, opaque
server-generated UUID, current environment, generation, revision, platform,
private token and seven-day renewable lease. The JWT session_id must exist
in auth.sessions for auth.uid(), with not_after checked; membership must be
active. Open in a different environment retires the previous token/generation.
Register and rotate require exact generation/revision, globally unique token,
bounded opaque input, generic conflict error. All writes serialize using a
transaction lock. Retire clears the token; close tombstones the session;
Auth session deletion cascades. Membership deactivation/deletion retires
the binding transactionally. The private active_bindings view rechecks
session, membership and expiry. No new Realtime table or public token read.

Client uses OperationalReadScope, explicit repository calls only, no local
token persistence or automatic provider collection. Logout and environment
switch try to retire the server binding before continuing existing Auth flow.
Offline or server-unreachable logout cannot guarantee instantaneous remote
retirement; it still retires local scope, and server session/lease/membership
checks remain required. New session cannot claim a live token held by a
different session. Expired token can be reclaimed; a stale lease is never
eligible. Browser tabs sharing an Auth session share a logical binding.
Actual provider token ownership verification, platform-specific token
acquisition/refresh and sending are R3.6; opaque input alone is not evidence
of FCM/APNs ownership. Event permission revocation is enforced by R3.2
recipient eligibility at delivery, not by treating a device as an event grant.
R3.5 is not homologated until full isolated CI succeeds.

Acceptance candidates: 26 pgTAP assertions, actual two-session compare-and-swap contention, three unit tests and mandatory live SDK registry marker. No results asserted before CI.

Token uniqueness uses a fixed SHA-256 digest index rather than indexing arbitrary token text; avoids index-size errors leaking token data. Tests exercise the full 4096-character bound and invalid whitespace. Raw tokens remain restricted to the private table; no provider integration is enabled.
