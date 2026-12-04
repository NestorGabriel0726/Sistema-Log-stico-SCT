# R3.6-F3 — private FID proof, fixture-only
Baseline 33452b1 (DB 123, Flutter 191, Realtime 80, Firebase probe 4).
New migration adds a separate private schema and NOLOGIN non-inheriting
fixture verifier identity, never API, service_role, authenticator or
simulated worker. No login/real runtime, no public RPC/HTTP gateway, no
provider credentials, no new queue, no real destinations. Control OFF
and allowlist empty. real_destinations is structurally empty even after
successful fixture proof. Existing migrations, client and worker unchanged.
F3 gate: 63 migrations; 46 SQL suites, 1146 pgTAP (22 new); real DB
loopback fixture, pure WebCrypto tests, full accumulated Flutter/Realtime/F2
gates. New migration filename follows established chronological sequence;
local Supabase CLI, Postgres, Deno and Docker unavailable, actual validation
via pinned CI.

Trust: repository accepts only fixed SQL calls with parameters and a
verified-session-bound connection. Disposable test bridge sets JWT claims
with owner-only SET ROLE. It does NOT authenticate external JWTs; real
gateway, runtime credentials, Android Keystore and attestation remain
blocked for F4/F5/F6. The isolated verifier alone can call complete_verified
after WebCrypto ECDSA verification; no signature boolean/client-supplied
attestation in public SQL. A compromised trusted verifier is outside this
boundary; production service identity design/verification is a later gate.
SQL checks exact existing secure session/context, current membership,
generation/revision and allowlist before every protected operation. Scope
is immutable; consent explicit; exact scope revoke, binding revision/
environment/logout/membership/auth session retirement cascade, kill
switch or changed allowlist delete scope/proof/challenge. No resurrection.
Real-namespace fixture proof not linked to simulated proof tables; no
mutation of simulated consent or proof. FID format 22 URL-safe chars
prefix c-f (verify physical SDK in F6); never fallback to legacy tokens.
Project/app/installation/key allowlist is preapproved and unique across
accounts/environments in that project/app; reassign requires retire and
fresh allowlist. Conservative pilot policy: no live cross-scope takeover,
even after possession proof; explicitly retire/expire then issue fresh
challenge. Pending rotation preserves prior proof, atomic completion
deletes conflicting pending claims. Global advisory lock reused from R3.5
to serialize CAS, no network under DB locks. Consider lock performance
before production. Rate 5/h user, session, namespace FID hash, trusted IP
digest; 200/24h global, 1000 reservations lifetime fixture (fail closed).
History persists after session deletion; bound at 1000; expired challenges
are cleaned on begin, stale proof expiry checked and replaced only after
valid proof. Real IP derivation/gateway and retention/operational cleanup
must be reviewed before production; no claim of trusted IP at HTTP boundary.
Nonce 32 bytes CSPRNG, expiry 5min DB clock, single durable start before
fake HTTP, no automatic retry. Begin only returns opaque UUID. P-256 raw
uncompressed public key 65 bytes, raw IEEE P1363 signature 64 bytes
(r||s), SHA-256. Canonical UTF-8 JSON array domain separation includes
scope/session/account/env/device/gen/rev/FCM/ANDROID/FID/project/app/
installation/key hash/challenge/FID hash/label/nonce. FID hash namespace
SHA256 over canonical provider/project/app/FID, FID not a password.
Fresh random 256-bit DEK and 96-bit AES-GCM nonce per field, 128-bit tag,
separate AAD for payload and wrap including key ID. KEK never in DB:
fake nonexportable in-memory WebCrypto key only in tests, independent of
simulated R3.6-B proof_keys; no actual KMS secret. Rewrap verifies
ciphertext and CAS exact old envelope; failed KMS or tamper denies.
Plaintext in JS transient memory only, zeroed typed arrays best-effort;
JS strings/GC cannot guarantee wiping, no logs. No proof nonce retained
after promotion. No network in contract; fake HTTP only loopback with
Deno restricted permissions. A provider acceptance alone never proves
ownership. Physical possession, real provider FID provenance, real external
custody and key attestation are not established here. Push endpoint
index.ts unchanged. No production rollout or F4 without authorization.
A durable start may race with revocation after the DB commits; no real
delivery exists here and F4 must recheck before external dispatch.
Preflight branch sct/r36f3-preflight runs all four prior workflows with
same gates and new DB tests. Only promote exact passing commit using
expected HEAD fast-forward. No hosted Supabase operation.

Preventive review: actual JS syntax parsed in V8 (5 modules), pgTAP plan equals 22 assertions. Portable PostgreSQL regex anchors and quantifier corrected before any branch push. Binding retirement also checks device ID and secure mode; control deletion retires scopes. Recheck started challenge after custody decryption before fake delivery. Tests independently isolate account, FID, IP, daily and fixture lifetime limits, and attempt stale completion with a valid losing key signature. Full cryptographic execution and database syntax/behavior still require actual CI.
