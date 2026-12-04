# R3.6-D — Restricted simulated worker candidate

Baseline 4cbd011. No real provider, login credential, deployed scheduler or
hosted operation. Disabled HTTP stub returns 503 without reading/logging
request. Private NOLOGIN role sct_push_worker_simulated has only seven
definer wrappers and no queue table/proof/crypto access; no runtime or API role membership
or API grants; only the privileged postgres owner may SET ROLE without inheritance. The local test uses owner SET LOCAL ROLE, not a deployed
service credential. Explicit future runtime provisioning is a separate gate.

Durable singleton run fence 60s, one run at a time, 45s worker budget,
10s adapter timeout, sequential claims up to 50 (no speculative 50 leases).
Exact job lease + run fence; each begin and finish reuses R3.6-C and
revalidates R3.2/R3.6-B. Recovery uses the existing crash boundary.
Persistent breaker opens for 401/403 and requires privileged manual reset;
no automatic retries or public reset RPC. Real provider/project-specific
breakers and scheduler not configured. Only loopback HTTP simulation,
fixed wake-up body, no job IDs/tokens/content/headers forwarded, redirects
denied. No external credential or request endpoint can enable it.
Unknown/network/timeout outcome is ambiguous, no automatic replay.
429/503 explicit retry 60/120/240/480 + up to 29s jitter capped at 480;
Retry-After seconds or IMF-fixdate honored up to 900 (longer means expiry,
not earlier retry). Five started attempts, 15-minute TTL unchanged.
C finish contract widened by new versioned migration only for long
Retry-After. Confirmed synthetic UNREGISTERED invalidates exact proof
revision; INVALID_ARGUMENT does not invalidate. Completion is simulated
only; no mark-read. Aggregate counts, redacted fixed classification,
no raw exception/provider bodies or identifiers in worker summary.
Latency/network budget depends on bounded repository operations; the
disposable psql test bridge enforces statement and connection timeouts.
No production database transport/login or scheduler has been provisioned.

Preflight: Node 22 executed six tests using Deno.test shim against the
portable JavaScript implementation. Deno/PG/Supabase CLI not installed in
the local authoring environment; full Deno/SQL integration remains CI gate.
No previous migration modified.

Acceptance: 51 new pgTAP assertions, six portable unit tests executed with Node 22 and exact Git blob hashes verified (6691489459d42a77549d9d75e5ec06130ef1400e and 40e32db884fe0c0e46161f48933060dcb82cee7f). Local Node HTTP loopback preflight passed fixed body, no authorization header and header-only response. Deno v2.5.6 pinned in DB CI; actual integrated Deno/psql test asserts simultaneous run acquisition, denied direct access, 200/429/503/400/403 through fake local HTTP, retry deadline, unread history, no early retry, persistent breaker and zero real destinations. SQL tests cover exact proof invalidation, rotation and crash fencing. The integration fixture clears only disposable outbox rows after previous suites, never hosted data. No new Flutter production changes. Final CI gate required.

Final preventive review: shared fixed parameterized repository contract (seven unit tests total, all passed on Node 22); live Deno test uses that same module through a disposable local-only psql bridge. Verified exact staged worker and test blobs against locally executed source; no production connector provisioned. The owner-only fixture is never used against a hosted database.

F1: Database 117 reached R3.6-D migration but aborted with UNSAFE_SIMULATED_WORKER_ROLE; Realtime 74 reset failed before SDK validation. PostgreSQL 17 automatically grants ADMIN to a non-superuser CREATEROLE creator, unlike a superuser (https://www.postgresql.org/docs/17/role-attributes.html). Rejecting every pg_auth_members row was incompatible with Supabase's non-superuser postgres owner. Set createrole_self_grant to empty for creation; permit only postgres membership with INHERIT FALSE, explicit SET TRUE for owner administration and local acceptance, reject all outgoing role grants and all other incoming members, and check API roles have no transitive membership. Five new pgTAP assertions; 56 total. No runtime login, password or API grants. Flutter 182 passed 1401 tests with 179 analyzer findings. Earlier migrations unchanged; this unhomologated migration is corrected in place to preserve the 62-migration sequence. Full clean CI mandatory.
