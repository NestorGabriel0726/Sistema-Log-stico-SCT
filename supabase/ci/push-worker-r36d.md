# R3.6-D — Restricted simulated worker candidate

Baseline 4cbd011. No real provider, login credential, deployed scheduler or
hosted operation. Disabled HTTP stub returns 503 without reading/logging
request. Private NOLOGIN role sct_push_worker_simulated has only seven
definer wrappers and no queue table/proof/crypto access; no role membership
or API grants. The local test uses owner SET LOCAL ROLE, not a deployed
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
