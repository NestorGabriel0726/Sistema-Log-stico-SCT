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

## R2.1-F9 — PKCE initialization

Run 25 stopped at auth_signup, line 120, before a channel was created.
The locked dependencies are supabase_flutter 2.18.3, supabase 2.16.5,
gotrue 2.27.3 and realtime_client 2.13.2. In the tagged supabase 2.16.5
source, AuthClientOptions defaults to PKCE and nullable pkceAsyncStorage;
the constructor passes it unchanged into the Auth client. In tagged
GoTrue 2.27.3, email signUp calls _generatePKCECodeChallenge before the
HTTP request; it requires async storage to persist the verifier.

The live test now first reproduces that exact missing-storage assertion
using the original constructor, requires no session and rejects unrelated
exceptions. A second client uses explicit PKCE and per-test asynchronous
memory storage. It must actually store the verifier, authenticate against
local Auth, pass the existing RLS read, private channel, committed UPDATE,
CDC delivery and authenticated readback checks. No implicit-flow downgrade,
mock session, privileged client, public channel fallback or relaxed RLS.
Storage is cleared during cleanup. Logs include only fixed markers and
sanitized categories. Runtime confirmation requires the new Realtime CI.

Source references (version tags):
- https://github.com/supabase/supabase-flutter/blob/supabase-v2.16.5/packages/supabase/lib/src/supabase_client_options.dart
- https://github.com/supabase/supabase-flutter/blob/supabase-v2.16.5/packages/supabase/lib/src/supabase_client.dart
- https://github.com/supabase/supabase-flutter/blob/gotrue-v2.27.3/packages/gotrue/lib/src/gotrue_client.dart
