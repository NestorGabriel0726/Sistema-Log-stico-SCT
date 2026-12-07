# R3.6-F4 — preflight increment 1 (not homologated)
Baseline 070f718: DB 125, Flutter 193, Realtime 82, Firebase SDK Probe 6, all passed.
No production activation or promotion. The exact original F4/F5/F6 specification was
not recovered; this incremental plan is derived from F3's documented open gates.
## Increment 1: pure verified-session boundary
- Accept only ES256 P-256, exact configured HTTPS issuer, authenticated audience and role,
  bounded token and trusted pinned public JWKs. No remote key retrieval from token headers.
- Verify signature before interpreting claims; require UUID user/session, integer exp/iat,
  optional nbf, and deny anonymous sessions. Return only verified identity.
- Independent injected live-session check must affirm exact ownership and active session;
  failures and expiry during lookup deny. No authorization based on user metadata.
- No runtime, endpoint, network, DB role, secrets, provider adapter or existing F3 changes.
- Unsupported signing algorithms, key discovery/rotation, live Auth, DB-session binding,
  production identity, and request/IP controls remain deployment blockers.
## Remaining F4 gates (working scope; do not promote this increment alone)
1. Verify actual pinned Supabase Auth signing mode and live session ownership/revocation in
   disposable CI. Design trusted key refresh and error handling; fail closed.
2. Bind the verified identity to a restricted database adapter; no service_role,
   arbitrary SQL, spoofed claims or client-controlled trusted IP. Check existing membership,
   device binding, scope and revocation atomically.
3. Define bounded request contract and fixed operation allowlist; no plaintext logs,
   no JWT leakage, no retry of consumed challenges. Test malformed/oversized inputs,
   rate limits, concurrency and post-custody pre-dispatch revalidation.
4. Android Keystore and attestation contract, including canonical ECDSA conversion and
   fail-closed validation; use fixtures until physical validation is authorized.
5. Preserve F3's zero real destinations and default-off control. Test full accumulated
   DB, Flutter, Realtime and Firebase probes plus F4 mandatory markers on the same commit.
6. Promote exact passing commit with expected HEAD; no hosted mutation.
F5/F6: external credential/custody provisioning and physical provider validation remain
blocked until actual prerequisites and safe test configuration are available.
References: https://supabase.com/docs/guides/auth/jwts
https://supabase.com/docs/guides/auth/sessions

## Increment 1 verification
Node 22.16.0: six tests passed, zero failed, including independent zero-lookup
assertions for rejected signature and claims. Local tested files matched the
remote Git blob hashes (gate 2ea8e962e79ab7a8ff3569d5d2ae184a6f4f8537;
tests 5df9fbd1c66abd57c94dc5761518692e2887f7d2).
The first dedicated CI run on f93f399 passed; final cumulative gates are required
again on the same current commit. Existing workflow branch predicates now include
sct/r36f4-preflight without removing or weakening previously accepted conditions.

## Increment 2 — bounded request boundary (preflight only)
Fixed open/begin/complete/revoke allowlist, 2048-byte actual stream cap, strict JSON
shape and value validation, verified session before any proof adapter, transport-only IP
digest, opaque result allowlist and uniform redacted denial. No dispatch or rotate route,
no network listener or deployed endpoint. Tests use actual ES256 signatures and injected
fixture adapters, not live Supabase Auth or PostgreSQL. Transport provenance, atomic
DB binding, rate/timeout at ingress and independent pre-dispatch checks remain blockers.

## Increment 3 — actual Auth and fixture DB bridge (CI candidate)
Use only the disposable loopback GoTrue /user endpoint to authenticate actual
JWTs, report the effective signing algorithm, and independently check exact
user/session ownership and expiry in auth.sessions. Exercise the existing F3
fixed SQL contracts through the restricted NOLOGIN fixture role, with two
accounts, two sessions of one account, tampered signature, real session deletion,
retirement and zero provider calls. The owner-only psql bridge is test code,
not a production driver. The ES256 production candidate remains unchanged;
local Auth acceptance does not authorize HS256 in that candidate. No hosted
access or runtime service credentials. Await mandatory live markers and all CI.

## Increment 4 — independently authenticated restricted fixture service
The CI-only PostgreSQL login uses a fresh random secret in process memory, NOINHERIT,
NO elevated attributes, and explicit SET membership of the existing private fixture
role. Proof operations connect as that login, not postgres. Negative controls deny
SET ROLE to privileged/API roles, direct auth/private reads, switch modification,
and private function invocation before SET ROLE. Owner is still used for fixture
setup and independent live-session lookup only. The login is dropped in finally.
No migration or deployed identity; production credentials, narrow session-check
adapter and operational trust boundary remain pending. The trusted verifier can
set claims by design; direct possession of its DB credential is outside this test.

## Increment 5 — Android Keystore preflight
Internal Android-only Java implementation; no channel, background registration or
network activation. P-256 SHA256withECDSA in AndroidKeyStore; private key never
exported. Strict DER to 64-byte P1363 and exact F3 transcript; public key is raw
65-byte SEC1. Persistent app-local ledger reserves installation IDs, rejects loss,
wrong key hash and reuse; revoke tombstones before deletion. Explicit new installation
must pass new server allowlist and proof, not replace the old key implicitly.
Emulator instrumentation tests non-exportability, loss by deletion, revocation,
replacement, strict DER and persistence across object recreation. Public synthetic
vectors only pass to unchanged F3 proof verifier in Node; mock repository retirement
is distinct from the existing live database revocation gates. No physical hardware
attestation, StrongBox requirement, Flutter integration, server orchestration or
production readiness claimed. Reinstall/data clear may remove local ledger; server
retirement and fresh allowlist remain mandatory. CI requires emulator + F3 markers.

## I5 correction 1 — emulator startup
Commit 93d8703: four cumulative workflows passed; F4 job compiled both APKs but
ADB wait-for-device timed out (124), before instrumentation. Emulator stderr was
redirected and unavailable, so the precise startup cause is not established.
Use isolated AVD home, explicit accelerated emulator/serial, supported SwiftShader
mode, prestarted ADB, bounded boot polling with process-liveness checks and failure
diagnostics from disposable emulator only. No change to crypto, instrumentation or
acceptance criteria. All five workflows must pass on the correction commit.

## I5 correction 2 — native emulator loader
Commit c1ea21b, F4 #11: both APK builds succeeded; emulator -version failed
with exit 127 on ubuntu-26.04 because libpulse.so.0 was absent. Pin only the
Android instrumentation job to ubuntu-24.04 and explicitly install libpulse0
and common emulator native runtime dependencies. Require loader presence,
report native linkage on failure, retain KVM and all instrumented/F3 acceptance
markers. No crypto or production changes. Rerun all five workflows on this commit.

## I5 correction 3 — matching disposable APK signers
Commit 5561c4a, F4 #12 attempt 2: HTTP 429 did not recur, libpulse0 and KVM
passed, emulator boot completed in 28.2 s, both APKs installed. Android denied
instrumentation because the test and target signing certificates did not match.
Use a fresh ephemeral RSA signing fixture for disposable copies of both APKs;
verify both APK signatures and require one identical SHA-256 signer digest before
installation. Remove the temporary signing key immediately and copies on exit.
Original build outputs, application configuration, AndroidKeyStore proof keys,
F3 verifier and acceptance markers are unchanged. No production signing key,
credentials or deployment. All five workflows required on the correction commit.

## I5 correction 4 — shell syntax and signer comparison
Commit da8ffd4, F4 #13: emulator boot completed and temporary RSA key generated;
script failed with unmatched single quote (exit 2). The signer digest regex was
corrupted by replacement-string expansion, inserting a duplicate trailing block.
Restore the exact 64-hex-character digest check and remove the duplicated block.
Require bash -n before Flutter setup/builds. The corrected comparison fragment
was locally checked for matching, unequal, malformed and duplicate signer output.
No changes to test assertions or production configuration. All five workflows required.

## I5 correction 5 — pinned signer and explicit validation
Commit dfc1d2f: shell syntax, APK builds and emulator boot passed; signer stage
failed silently with exit 1. Exact failing comparison is not known. Pin SDK
build-tools 35.0.0; verify each signed disposable APK and one signer, compare
its SHA-256 against the DER certificate exported from the fresh fixture keystore,
and compare both digests. Emit only public signer metadata and stage-specific errors.
Realtime #93 separately failed during local tenant administration; no Realtime
code or policy was modified. All five workflows must pass on the new commit.

## I5 correction 6 — instrumentation exit capture and log contract
Commit e7953e0, F4 Session Gate Preflight #15 attempt 2 (job android-keystore
145510172350): emulator boot, matching disposable APK signatures and the
AndroidKeyStore PASS stream marker all succeeded. The step then exited 1 before
`PASS: R3.6-F4 mandatory Android Keystore and F3 interop gates verified`. The
captured log showed only the Instrumentation `stream` payload and no visible
`INSTRUMENTATION_CODE: -1`; with `set -euo pipefail` and
`am instrument | tee`, Android `Activity.RESULT_OK` (-1) commonly surfaces as
shell status 255 and aborts before the mandatory greps, `run-as` vector extract
and F3 interop. Not HTTP 429.

Fix without weakening acceptance: capture stdout+stderr to a durable log; wrap
`am instrument` so the remote shell always prints `SCT_AM_EXIT:$?` after am;
require both the Keystore PASS marker and `INSTRUMENTATION_CODE: -1` via
`tool/ci/r36f4_assert_instrumentation_log.sh`; reject failure markers; accept
wrapper exit 0 or 255 only when those markers are present; then extract the
vector with `run-as` and run the unchanged F3 verifier. Fixture regressions for
success, missing code and failed instrumentation run in the session-gate job.
All five workflows must pass on the correction commit.

## I5 correction 7 — raw instrumentation protocol without stream key
Commit dc4f1ba, android-keystore job 146799861500: disposable emulator boot,
matching APK signatures and the Keystore PASS text succeeded; `SCT_AM_EXIT:0`
appeared exactly once; assert still failed with
`Missing INSTRUMENTATION_CODE: -1`. The special Instrumentation result key
`stream` surfaced the PASS marker without a durable `INSTRUMENTATION_CODE`
line on API 35.

Fix without weakening acceptance: drop the `stream` key; publish normal
`sct_keystore` / `sct_pass_marker` bundle fields; run `am instrument -w -r`;
require unique `INSTRUMENTATION_CODE: -1`, unique `SCT_AM_EXIT` (0|255), the
PASS marker, and `INSTRUMENTATION_RESULT: sct_keystore=PASS`; reject duplicates,
unexpected codes and contradiction markers; then `run-as` extract + F3 verifier
+ final I5 marker remain mandatory. All five workflows must pass.

## Increment 6 — cryptographic device attestation (I6)
Baseline I5 homologated at `4811e3a`. First I6 implementation tip `8ba780f`
is retained as evidence only and is **not homologated** (independent audit
findings C1–C8). Corrective I6 must clear C1–C8 and the five workflows on the
same commit before any homologation.

I6 adds server-side Android Key Attestation verification. Non-exportable
Keystore keys (I5) are necessary but **not sufficient** as hardware attestation.

### Trust boundaries
| Concept | Role in SCT |
|---|---|
| Android Keystore | Local non-exportable key custody (I5) |
| Android Key Attestation | X.509 chain + OID 1.3.6.1.4.1.11129.2.1.17 describing key/app/challenge |
| Play Integrity | Separate Google integrity signal; **out of I6 scope** |
| Possession proof (F3) | ECDSA over canonical transcript; attestation does not replace it |

Validation **must** run on a trusted server. The client must never declare an
installation attested. Client-supplied roots are never trusted. Experimental
fixture roots are isolated from Google Hardware Attestation roots.

### Official Google Hardware Attestation roots
Source: https://developer.android.com/privacy-and-security/security-key-attestation  
Update policy: pin both current roots from that page; refresh when Google
publishes replacements; never mix experimental SCT fixture roots into
production anchors.

| id | role | SHA-256 (DER) |
|---|---|---|
| google-rsa-current | current | `cedb1cb6dc896ae5ec797348bce9286753c2b38ee71ce0fbe34a9a1248800dfc` |
| google-ec-2026-02 | current (signs chains from 2026-02-01) | `6d9db4ce6c5c0b293166d08986e05774a8776ceb525d9e4329520de12ba4bcc0` |
| google-rsa-prev-2016 | previously issued | `c1984a3ef45c1e2a918551de10603c86f7051b2249c4891cae3230eabd0c97d5` |
| google-rsa-prev-2019 | previously issued | `1ef1a04b8ba58ab94589ac498c8982a783f24ea7307e0159a0c3a73b377d87cc` |
| google-rsa-prev-2021 | previously issued | `ab6641178a36e179aa0c1cdddf9a16eb45fa20943e2b8cd7c7c05c26cf8b487a` |

### Modes
- `production`: Google Hardware Attestation roots only; require
  `TrustedEnvironment` or `StrongBox` for attestation and keymaster levels;
  refuse Software; refuse experimental roots; refuse weakened minima;
  require fresh revocation data; require durable challenge store.
- `experimental`: pinned SCT experimental root only; Software allowed for
  fixtures; Google roots forbidden as experimental anchors; fake TEE/StrongBox
  elevation denied by default.

### Production acceptance gate
`I6_PRODUCTION_ACCEPTANCE.allowed = false` until later authorized increments
provide (1) **transactional** multi-process challenge persistence (process-local
JSON is explicitly insufficient), (2) a live Google attestation CRL feed
(`https://android.googleapis.com/attestation/status`), and (3) physical
hardware / RootOfTrust homologation outside experimental I6 scope.
Cryptographic contract tests and experimental mode remain available; production
success stays blocked.

### Corrective contract (C1–C12)
1. **C1 Extension binding:** OID 1.3.6.1.4.1.11129.2.1.17 is extracted only
   from the validated chain (first occurrence walking root→leaf). Detached
   `extensionDer` input is forbidden.
2. **C2 Challenge store:** `AttestationChallengeStore` is mandatory (issue
   before verify; expiry; single-use; atomic consume; durable path for
   restart). Silent empty `consumedChallengeHex` Sets are forbidden.
3. **C3 Identity binding:** account/environment/installation/session/publicKey
   must be non-empty and pre-bound at issue time by server authority. Late
   `bindingIndex` association is forbidden.
4. **C4 X.509 chain:** OpenSSL `-x509_strict` verify plus BasicConstraints,
   KeyUsage, issuer/subject linkage, critical CA flags, depth/size/duplicate
   limits, signatures, and temporal validity. Signature-only checks are not
   sufficient.
5. **C5 Revocation:** serials normalized as lowercase hex with leading zeros
   stripped; digit-only hex is never reinterpreted as decimal. Production
   without fresh revocation data is denied (checked before trust-anchor so
   the control is reachable).
6. **C6 Google roots:** both current official roots (RSA + Feb 2026 EC) plus
   previously issued roots pinned; absolute isolation from experimental roots.
7. **C7 mergeAuth:** hardware-required crypto properties cannot be satisfied
   by SoftwareEnforced alone; contradictory software/tee fields denied.
8. **C8 Tests:** original 20 contract tests preserved (adapted to new
   contract) plus C1–C8 regressions; fixtures embed signed extensions in
   certificates.
9. **C9 Attested key binding:** first trusted extension must be on the leaf
   (`I6_ATTESTATION_EXTENSION_POLICY.requireLeafExtension`). Intermediate-only
   extensions do not attest the leaf application key; broader Android
   RKP/intermediate-first patterns are deferred. Extension cert SPKI must
   equal leaf SPKI and expected key.
10. **C10 Challenge-store atomicity classes:** in-process atomicity ≠
    process-restart JSON persistence ≠ multi-process atomicity ≠ production
    transactional storage. Binding identity is canonical JSON (not `|`
    concatenation). Installation IDs are UUID-validated. Server clock is
    authoritative (`now`). JSON durability remains non-transactional;
    production requires `persistenceClass === transactional` (unimplemented).
11. **C11 Validated path fidelity:** OpenSSL verify uses `-CAfile` tip with
    `-no-CAfile/-no-CApath/-no-CAstore` (no system-root fallback); rejects
    multi-cert PEM entries; DER-identity duplicates; temp files mode 0700/0600
    with cleanup; openssl spawn timeout/maxBuffer limits; `-show_chain` must
    list **exactly** the interpreted leaf→root certs (subject match per depth;
    no permissive `depth=0`-only fallback).
12. **C12 RootOfTrust / schema fidelity:** ASN.1 tag 704; `SecurityLevel` and
    `VerifiedBootState` are **ENUMERATED** (INTEGER encodings rejected);
    `verifiedBootHash` required for `attestationVersion >= 3`, absent for v1/v2
    per https://source.android.com/docs/security/features/keystore/attestation#schema.
    Hardware/production paths require teeEnforced.RootOfTrust with
    `deviceLocked=true` and `verifiedBootState=Verified`; unknown auth tags fail
    closed. Experimental Software may omit RoT. This is **not** physical
    hardware homologation.

### Acceptance criteria
1. Challenge (≥128 bits) bound exactly in attestation extension inside the
   validated certificate (not a detached blob).
2. Leaf public key matches expected SEC1 P-256 key.
3. Full X.509 chain validation (C4) and pinned trust anchors verified.
4. First trusted KeyDescription from root→leaf parsed strictly (fail closed).
5. Package name + app signing-cert SHA-256 digest match policy.
6. Key properties: EC P-256, SHA-256, PURPOSE SIGN, origin generated;
   hardware props from teeEnforced when TEE/StrongBox claimed.
7. Replay: challenge pre-issued, consumed once, expiry enforced.
8. Revocation: hex serial denylist; production requires fresh status.
9. Isolation: pre-bound account/environment/installation/session/key.
10. Emulator/AVD limitation documented: no production hardware attestation claim.
11. I5 markers + F3 interop remain mandatory; five workflows green on same commit.
12. Zero real destinations; no external credentials; no F5/promotion.
13. Homologation requires C1–C8 closed; five green workflows alone are not
    sufficient while known security gaps remain.

### Emulator limitation
Disposable CI AVD (`sdk_phone64_x86_64`) does not provide Google Hardware
Attestation roots / TEE/StrongBox guarantees. I6 validates contracts with
isolated OpenSSL-backed experimental fixtures. An on-device probe may record
chain depth hints but never upgrades Software/emulator material to production
trust. Physical hardware attestation remains a later authorized gate.

## Increment 7 — gateway ingress controls (I7)

Baseline I6 homologated at `3f7dcb7`. I7 adds fail-closed ingress protection to
the fixture FID gateway without deploying a public listener or enabling real
dispatch.

### Controls
1. **Pre-auth** sliding window keyed only by trusted transport digest from
   `ipDigestForTransport(transport)`. Never `X-Forwarded-For`, `X-Real-IP`,
   JSON `ip` / `userId` / `sessionId` fields.
2. **Post-auth** sliding window keyed by verified `userId|sessionId` from the
   session gate only.
3. **Concurrency** slots: process-global and per verified identity.
4. **Request timeout** wall-clock budget around the handler.
5. **preDispatchRevalidate** optional hook after auth / before proof mutation
   (still no real FCM / provider). Must return exactly `true`.

### Persistence honesty
`I7_INGRESS_PERSISTENCE.class = process-local-memory`, `distributed: false`.
Counters do **not** span Edge isolates or hosts. Do not claim cluster-wide
protection until an authorized shared store exists (out of I7).

### Defaults (fixture)
See `I7_INGRESS_DEFAULTS` in `gateway_ingress.mjs` (pre-auth 30/60s, post-auth
20/60s, global concurrency 4, identity concurrency 2, timeout 5s).

### Acceptance
- Existing I2 opaque denial / allowlist / body cap preserved.
- Positive + negative + concurrent + timeout + XFF isolation tests green.
- I6 attestation suite and I5 contracts unchanged.
- Zero real destinations; production attestation remains blocked.
- Five workflows green on the I7 tip for homologation.

## Increment 8 — transactional attestation challenge store (I8)

I8 adds Postgres-backed transactional persistence for Android Key Attestation
challenges without enabling production acceptance.

### Schema
- `sct_attestation_private.challenges` + `issue_challenge` / `consume_challenge`
- Role `sct_attestation_fixture` NOLOGIN, EXECUTE-only, no direct table DML
- New migration only (`20261207190000_…`); prior F3 migrations untouched

### Contracts preserved
- Pre-issue, single-use consume, expiry, canonical JSON binding (C1–C12)
- Environment isolation via binding_key / environment_id
- `TransactionalAttestationChallengeStore.persistenceClass === transactional`
- `I6_PRODUCTION_ACCEPTANCE.allowed` remains **false** (CRL + HW + gate)

### Tests
- Node fixture transactional query (session-gate / attestation suite)
- pgTAP `r36f4_attestation_challenge_test.sql` in Database Validation

## Increment 9 — fixture attestation revocation (I9)

I9 adds an isolated Google Key Attestation **status JSON** parser and
fail-closed freshness/serial contracts. Live fetch of
`android.googleapis.com/attestation/status` remains **out of scope** (I13).

### Contracts
- `parseAttestationStatusDocument` / `revocationFromFixtureStatus`
- `available`, `fresh`, `fetchedAt`, `maxAgeMs`, hex serial normalization
- Unknown statuses, malformed docs, ambiguous serials → deny
- SUSPENDED treated as deny for SCT
- `I9_REVOCATION_SOURCE.liveFeedWired = false`
- Production acceptance gate remains closed

## Increment 10 — conditioned Android FID adapter shell (I10)

Flutter MethodChannel bridge to `FidProofKeyStore` (`sct.fid.keystore/v1`).
Default DI remains `DisabledPushAdapter`. Opt-in only via
`--dart-define=SCT_F4_CONDITIONED_ANDROID=true` on Android.

### Guarantees
- No Firebase / FCM / auto-init / real send
- Endpoint is a local fixture FID shape only
- OS notification permission never requested by this shell
- Multiplatform: non-Android and default builds stay disabled

## Increment 11 — unified kill switch (I11)

Single process-local control spanning claim / begin / dispatch / proof / retry
(plus acquire, open, complete, revoke, worker). Default **OFF**.

### Guarantees
- `allowRealHttp` permanently false — cannot re-enable `PUSH_DISABLED` HTTP entry
- Flutter/client preference cannot override server OFF
- Production attestation remains blocked
- Optional `killSwitch` on fixture gateway; OFF denies open/begin/complete/revoke
- `withKillSwitchWorker` wraps simulated worker; OFF returns disabled even if `enabled:true`
- Persistence: process-local (`distributed: false`)

### Tests
- `r36f4_kill_switch_test.mjs` + Flutter `push_kill_switch_test.dart`

## Increment 12 — real worker disabled + scheduler auth (I12)

Skeleton `runRealWorker` for the F1-row “worker real DESABILITADO” path.
External dispatch cannot be armed. Scheduler auth is fixture HMAC-digest
compare, fail-closed, not deployed.

### Guarantees
- `I12_REAL_WORKER.enabled=false`, `externalDispatch=false`, `kms=FAKE_ONLY`
- `allowExternal:true` always denied
- Scheduler proof: `Authorization: Scheduler <hex64>`; rejects XFF / Bearer / replay / skew
- Optional kill-switch integration (I11)
- Simulated D contracts reused for fixture-only runs after auth
- Loopback adapter restrictions preserved; no real destinations

### Tests
- `r36f4_real_worker_test.mjs`

## Increment 16 — secret scan consolidation (I16)

Fail-closed credential scan over the tip tree and pertinent branch history.
Findings report **rule / path / line / fingerprint only** — never secret values.

### Coverage
- PEM private keys, AWS AKIA, GitHub PAT, Slack, Stripe live, Google API keys
- Assigned high-entropy `api_key` / `secret_key` / `private_key` / `access_token` literals
- Service-role JWT assignment shapes
- `--self-test` proves detectors fire on synthetic samples without echoing them
- Workflow `r36f4-secret-scan.yml` + session-gate gate

### Non-goals
- Does not unlock production attestation, F5, or real send
- Does not mutate hosted Supabase
- 5-build / R8 release mapping remains enforced by Flutter + F2 probe workflows

## Consolidation audit (post I7–I16 complementary)

### I7 process-local honesty
Ingress counters/slots are **process-local memory only** (`I7_INGRESS_PERSISTENCE.distributed=false`).
Timeouts abort an `AbortSignal` and `abortRace` prevents late proof results from becoming HTTP 200.
In-flight adapter work that ignores abort may still mutate backend state; clients never observe success after timeout.

### I8 live Postgres adapter
`r36f4_attestation_tx_live_test.mjs` drives `TransactionalAttestationChallengeStore` through real `psql` against disposable CI Postgres (issue/consume/replay/isolation/concurrency/expiry/rollback/sync-async guard). pgTAP SQL remains complementary, not sole evidence.
`verifyAndroidKeyAttestationAsync` + `asyncQuery:true` binds full cryptographic verify to `consumeAsync` (single-use / isolation / I6 contracts). Sync verify remains for fixture sync query; live PG refuses sync without starting SQL. Challenge hex validators use length+charset (PostgreSQL `{m,n}` upper bound ≤255).

### I10 experimental contract boundary
Conditioned adapter: `receiveProof` / `receiveAuthorizedProof` require `localPilotConsent` + `proofArgsFactory` + Keystore `signProof`. Binding is an immutable `FidProofBundle` (challenge↔nonce↔signature↔installation↔session); mutable `lastSignatureHex` is a read-through getter only.
**Remaining external deps:** real FID/FCM issuance, Flutter `DeviceProofRepository` signature submit path, server complete wiring for ECDSA from the Flutter client. Default DI stays disabled / non-operational. FCM flows remain off.

### I11 kill switch mandatory
Omitting `killSwitch` on the fixture gateway defaults to **OFF** (no implicit allow). `runRealWorker` requires an armed kill switch and routes claim/begin/dispatch/retry through `withKillSwitchWorker` (entry allow alone is insufficient).

### I12 controlled adapters + HMAC scheduler
Adapter trust is a WeakSet factory registry; `markControlledAdapter` is module-private (not exported). Only `loopbackAdapter` / `fakeControlledAdapter` mint trust; raw handler identity stays unregistered. Symbol/property tags are diagnostic only. Only synthetic LOOPBACK_SIMULATED / FAKE_CONTROLLED destinations. Scheduler uses HMAC-SHA256 bound to audience/purpose/operationId/iat/jti with mandatory replay store.

### I16 coverage
Tip tree walk includes code, `.github` workflows/configs, docs, and tool/ci; history scan on branch range; findings metadata-only.
