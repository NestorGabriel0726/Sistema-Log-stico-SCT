# SCT — R3.6-F4 experimental preflight (I13/I14/I15)

**FIXTURE ONLY. Not production code.** Baseline: e1a1ca2a4c73667b2712ca1c15e61ad041352fcb.
This directory is intentionally outside the Flutter, Android and Supabase runtime trees.
Do not import it into production, deploy it, expose it as an API or use it to authorize push operations.

- I13: simulated certificate revocation retrieval and fail-closed freshness cache.
- I15: simulated JWKS retrieval, key rotation and verification through the existing Session Gate.
- I14: single-process enrollment model, proof of possession and Java SE transcript interoperability.
- Consolidated: synthetic X.509 diagnostic harness; private fixture OID, disposable root, no Android attestation.
- All transport and live-scope checks are injected test doubles. No network, real credentials, hosted database or real sends.

Run from repository root with Node.js 22, OpenSSL 3 and a JDK:
    find prototypes -name '*test.mjs' -print0 | sort -z | xargs -0 node --test

The 78 prototype tests (including 12 shared strict JSON checks) are a subset of the 127-test local regression, not the complete project CI.
Production acceptance and operational authorization remain false. The 49 other local tests and the complete official gates are separate.

Remaining prerequisites: PostgreSQL transactional state and fencing, real session and environment authorization, Android Keystore generation with signed attestation challenge bound to the operational key, physical hardware and RootOfTrust verification, real authorized CRL/JWKS transport, bounded streaming and deployment of strict JSON validation, distributed controls, all mandatory workflows green on the same SHA. No F5, deployment or branch promotion.

## Native and official transport preflight

Baseline: 2c3f893 (six official workflows approved). The additional native path creates an attested pending installation key with an independently issued 32-byte challenge. No channel or activation is exposed. The emulator diagnostic validates the signed nonce and leaf key proof, not hardware trust or Google root policy. The full I6 verifier and previous I5 checks remain unchanged. The native diagnostic must pass in CI before further integration.

The official transport implementation in official/sources.mjs has explicit trusted-bootstrap opt-in, fixed HTTPS endpoints, bounded streamed UTF-8 decoding, strict JSON, HTTP freshness, fail-closed caches and original ES256 verification with a session callback. Its 13 tests use only injected responses; no hosted source is contacted. Real CRL/JWKS response compatibility, cache behavior, authoritative session integration and Deno/runtime validation remain pending. The current conservative freshness policy can deny valid but CDN-aged responses. No production authorization.

The 98-test CI job comprises the previous 78 tests, 13 official transport fixture tests and 7 synthetic native binding verifier tests. Native instrumentation is a separate mandatory job. No physical device, no durable pre-key reservation, no hosted changes and no F5.

## I14 transactional reservation diagnostic

The disposable PostgreSQL CI suite uses a separate sct_i14_ci schema, synthetic scope rows and the existing restricted fixture role. It stores the challenge hash before a public key exists, binds one key and attempt, checks expiry after row locks, and persists terminal states. It uses independent psql connections and a real ECDSA proof in the harness. The verifier result is trusted fixture input, never a public API. This schema is created and removed by the test harness, not a migration. No connection to any hosted project. The ten new tests are distinct from the 98 prototype tests. Production session/authorization, attestation verification, quotas, retention, operational activation and a verified versioned migration remain pending. No F5.

## Integrated transactional diagnostic

The database suite now also exercises a trusted CI orchestrator with JWT authentication, SQL pre-key reservation/claim/finalization, real certificate signatures, the unchanged I6 verifier, ECDSA proof of possession and refreshed revocation/JWKS caches. The eight new cases use synthetic certificate roots and sessions in disposable PostgreSQL; sources are injected responses, never actual network. The local I6 single-use challenge store is only an adapter after SQL claim. No positive production or operational result is possible. A final cache change between the last cache check and SQL commit remains a distributed fencing requirement; fixture scope checks are not production Auth, and the schema is not a versioned migration. Total database diagnostic suite: 18 tests; the 98 independent prototype tests remain unchanged.

## Distributed source epoch fencing (diagnostic only)

Before each refresh, the shared PostgreSQL fixture invalidates the previous source revision. Only a matching unpublished revision can publish a bounded deadline. The integrated diagnostic reserves a fence-required installation, captures both validated cache revisions before final session/CRL verification and passes those revisions and the verified JWT expiration to the final transaction. Finalization locks both source rows (CRL then JWKS), the scope and the reservation, and validates all deadlines against the database clock. The legacy fixture finalizer cannot finalize a fence-required installation. Revisions are recorded only on a successful diagnostic. Eight additional tests cover late publishers, cross-connection refresh, in-progress refresh, source/JWT expiry, namespace isolation and ACLs. Prior 18 cases are retained (26 total); 98 offline cases are unchanged. The source namespace is per synthetic environment, not the definitive global CRL/issuer model. This is not a migration, shared operational trust service or production authorization. Trusted fixture writers and session rows remain test infrastructure. No network, hosted mutation, physical hardware or F5.

Cache snapshots also carry the trusted diagnostic environment namespace; identical revision numbers from distinct environments cannot be substituted. The namespace isolation case exercises an otherwise active scope in a different environment.

## Versioned persistence candidate (owner-only)

The approved 26-test fixture remains unchanged. The new candidate SQL is separate from the synthetic CI schema and uses actual Auth sessions and active congregation membership under locks. It contains global CRL and project JWKS revision/hash fences, pre-key reservations, terminal diagnostic states and a conservative eight-active-reservation bound per account/environment. Both tables are private with RLS, all functions are SECURITY INVOKER, and no client, service or existing fixture role is granted any access. The JWKS source is unconfigured by default. The seven new cases use actual disposable local Auth signup and independent psql calls. CI creates the versioned filename with the pinned Supabase CLI and applies it locally, then records the migration filename/hash. No new checked-in migration until that validation passes. This is owner-only candidate storage, not production authentication, no HTTP listener or device activation. Quotas/retention, dedicated least-privilege runtime identity, verified cryptographic service integration and physical validation remain pending. iOS for 1752106 remains a documented outstanding gate; user authorized independent work, not bypassing final homologation.

## Checked-in migration — fd84cfd homologated baseline

The CLI-generated migration supabase/migrations/20261207232803_r36f4_enrollment_persistence.sql was applied in the disposable PostgreSQL run 47944121330, with SHA-256 8a5854cd9928c485709adf424996927350ecdde11f68dda17f0d5f9ebdd4bcea, and all seven persistence tests passed. The identical SQL blob is now checked into the migration history; the candidate file is retained as a byte-identical audit reference. CI verifies the digest, local migration history and all seven live tests after the normal reset, instead of creating a second migration. The 26 diagnostic tests and 98 offline tests remain mandatory. No runtime grants, hosted migration, network integration or production acceptance. The fd84cfd baseline includes all five platform builds, including iOS; the previous outstanding iOS run does not prevent work on this newer homologated baseline.

## Restricted diagnostic identities candidate (post-1fd7138)

The 66th migration and all previous gates remain unchanged. This new candidate creates two isolated NOLOGIN diagnostic roles with no parent memberships or privileged attributes. The publisher can only begin and publish refreshes; the verifier can only reserve, claim, finalize or retire exact identities. Private SECURITY DEFINER wrappers deliberately bridge owner-only storage; all public/client/service/old fixture grants are revoked, role membership and explicit SET ROLE are checked, and verifier claims must match account and session. The underlying live Auth and membership checks remain authoritative. Claims are trusted verifier inputs, not proof of JWT validity at the SQL boundary. Eight tests use independent short-lived CI logins, real local Auth tokens verified by /user, no runtime credentials and no provider. The migration is generated/applied only in disposable CI and is not yet checked into migrations. No deployment, hosted application, operational authorization or F5. This is not a production verifier identity, and end-to-end official transport, cryptographic service integration, quotas/retention and physical hardware remain pending.

### PostgreSQL 17 role-creation correction

The previous candidate failed closed because its blanket incoming-membership check also rejects the mandatory bootstrap grant to the non-superuser CREATEROLE creator. The correction sets createrole_self_grant locally to empty, requires postgres as migration owner and admits only a bootstrap-superuser grant (OID 10) to postgres with ADMIN true, INHERIT false and SET false. No other incoming membership or any outgoing membership is permitted at creation. Unsafe attributes, unexpected membership and transitive access have distinct diagnostic markers. The wrapper checks SET capability rather than membership alone. The same eight cases now also audit exact grant options and deny regrant by the temporary logins. All previous gates remain unchanged. The original error does not include the actual failing catalog row, so this cause is inferred from PostgreSQL 17 behavior and must be confirmed by CI. No permanent login or hosted changes.

## Checked-in restricted identities migration — 7c3618b homologated baseline

The CLI-generated migration supabase/migrations/20261208000905_r36f4_enrollment_service_identities.sql was applied in disposable PostgreSQL workflow 47950573396 with SHA-256 0d6b9ed3d14a4cb9bbf7ade3bc3dac0126b31594ca0649acfeae131e49a0dd49; eight independent diagnostic identity tests passed, without skipped cases. Realtime 120 and Flutter 232 subsequently passed their reruns on the same commit, completing six workflows and all thirteen jobs. The migration is checked in byte-identically; the candidate remains an audit reference. CI checks the file digest, migration history and all eight tests after normal reset, without generating or applying a duplicate. The 66th migration and all preceding checks remain unchanged. Permanent roles remain NOLOGIN; no application grants, actual runtime credentials, hosted changes or F5. The identities are a diagnostic boundary, not a deployed verifier. Official transport integration and physical attestation remain pending.

## Restricted official-source composition (d1b7838 baseline)

All 67 migrations and 13 jobs are approved on d1b7838. The new diagnostic composition uses private publisher and verifier contracts through separate trusted parameterized executors. The actual streamed bytes are hashed before parsing; the revision, hash and deadline are published through the publisher, and the verifier passes matching evidence to SQL only after unchanged I6/ES256/possession checks. Existing synthetic fence adapters remain compatible. Seven integration cases exercise independent temporary roles, actual local Auth session rows, synthetic ES256 JWT and certificate chains, exact document hashes, revocation, malformed refresh, logout and distributed fencing. The test-only owner session callback is explicitly not a runtime adapter. No external requests, hosted changes or provider. Actual Google/Supabase response compatibility, restricted live-session adapter and hardware attestation are still pending. The explicit official bootstrap uses fixed endpoints and is disabled by default; not a deployed service. No F5.
