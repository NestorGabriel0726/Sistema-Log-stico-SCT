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
