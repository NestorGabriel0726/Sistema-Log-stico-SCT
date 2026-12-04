# R2.1-F8 — SDK live-test diagnostics

The F7 Realtime job completed the entire adversarial Python suite, but
the real Dart SDK test failed with a generic catch. Do not infer a database
policy failure from that message.

The live SDK test reports fixed stage labels, a recognized error category,
allowlisted Auth/PostgREST codes or SQLSTATE, and a test-file line number.
It never prints an exception body, request/response, token, user identifier,
fixture row, or channel topic. Unknown exceptions are categorized as
unexpected. The existing test still fails if any required assertion fails.

Interpretation:
- local_key / client_create: local stack discovery and SDK setup.
- anonymous_no_channel: ensure the unauthenticated hub creates no channel.
- auth_signup / auth_password_login / auth_session: real Auth session.
- fixture_membership: committed synthetic membership and profile.
- authenticated_read: RLS-protected REST access to the synthetic event.
- private_channel_create / private_channel_ready / channel_count: actual
  SDK private channel and readiness signal.
- committed_update: fixture UPDATE must affect the expected event.
- cdc_delivery: real hub notification, with no polling substitute.
- updated_authenticated_read: RLS-protected read of the committed marker.

A stage marker is not proof of a later stage. Only the final success
marker and passing test prove delivery. Diagnose the first failed stage
before changing production behavior. No public channel fallback, weakened
RLS, ACL change, skipped assertions, or hosted administrative operation.
The 24 classifier cases, 10-table adversarial matrix, rejection, isolation,
revocation and DELETE checks remain required. Run all three CI workflows
after this diagnostic change.
