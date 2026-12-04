# R3.6-B — Device proof hardening candidate

Baseline 68c3acd (approved architecture). No dispatch, queue, real provider,
credentials, hosted operations or R3.6-C. Migration authored in repository;
local CLI unavailable here; clean reset in disposable CI required.

Legacy R3.5 logical register remains testable with a non-secret marker and
hash; legacy logical view renamed logical_bindings. active_bindings is
intentionally empty. The secure mode is irreversible for a session and
legacy open/register cannot mutate it. Legacy clear is no-op for secure
mode; exact CAS clear replaces it in auth selection. Logout tombstone and
membership revocation invalidate proof via trigger. All proofs simulated:
private test-only adapter has no grant to API roles or service_role.
Simulated proof never populates active_bindings. Public begin returns UUID
only; random 256-bit challenge, SHA-256 digest, five-minute expiry, single
delivery/consumption; consent exact revision, rate limit five starts per
account and token per hour. Global transaction lock preserves R3.5
serialization. Proof rotates via CAS, invalidates prior simulated binding
for same hash. No replay of obsolete context, no token returned.

Envelope encryption uses pgcrypto AES-256 with random per-challenge DEK
wrapped by versioned random DB-local KEK. Key table private; no external
credential. This protects against unauthorized API/row exposure, not a
privileged DBA or full database compromise. Production KMS/secret boundary,
IP-based rate limit, provider/project identity, platform attestation,
native installation-key binding and delivery are deferred gates (no real
provider in B). Legacy hash reservation is not a proof. Proof expires after
24h; no delivery while offline or simulated. No token persisted in Flutter.

Offline logout local controller retires lease; server close best effort.
No guarantee of instant server revocation offline. No actual delivery is
possible in B. Native endpoint cancellation and provider-side revocation require further
explicit implementation and testing before any real delivery. Test marker and regression required.

Offline journal: session UUID only, never JWT/token; memory retired before async persist. Restore retries close only with matching session. If storage inaccessible, proof provider fails closed. No claim of instantaneous remote logout. R3.5 SQL/concurrency assertions retained with only logical view name change; additional assertions establish real destination projection empty for logical and simulated proofs. 43 new pgTAP assertions, 3 Flutter tests, real environment CAS contention, live SDK proof marker. Full CI pending.

Second review: rate history survives session deletion, expired proof ciphertext is purged during new proof starts, departure is fenced by generation (allows retirement after a concurrent rotation within that generation), journal storage is bounded by timeout and reloads cross-tab state. Added proof-consumption race and consent withdrawal/envelope round-trip coverage. Periodic purge and production key custody remain activation gates.

F1: Database 110 passed all 60 migrations, 985 pgTAP (43 R3.6-B) and both new concurrency markers; Realtime 67 attempt 2 passed all accumulated SDK markers. Flutter 175 passed 1398 tests, failed one unchanged R1.1 test: hydration no longer issued ensure_profile_exists synchronously because R3.6-B awaited journal lookup first. Restore original initial profile request, fence after it, then reconcile only recognized session UUIDs, fence after lookup and close before publishing identity. Original R1.1 assertions unchanged. Added two tests for own-session reconciliation and external logout during the pending initial request. Full exact-HEAD regression required; not yet homologated.
