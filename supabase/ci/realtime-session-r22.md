# R2.2 — session lifecycle, increment A/B

Baseline: f9096a746be55ecf6c026810491d6bacbd026d38 (R2.1 homologated).

The hub correlates the current Auth user and JWT session_id. This is a
client lifecycle identifier, not a trusted authorization claim. RLS is
still authoritative. A normal token rotation retaining session_id must
not invalidate a watch. An absent/unrecognized session_id uses a
conservative token comparison. Sign-out, a different session and hub
disposal stop existing watches. A new session must start a new watch.

Each watch owns only its own private channels. Subscribe when listened to;
cancellation disables callbacks synchronously and removes owned channels.
Disposal stops all owned watches; a polling-only snapshot is also
invalidated. Failed transport cleanup does not enable local callbacks.
No public fallback, extra publication, new privileges or RLS change.
Network unsubscribe recovery is a separate R2.3 concern.

Snapshot refresh checks the context before and after each read; session
invalidation stops its timer and drops late results. An already-issued
request is not rolled back or forcibly canceled. Invalidation produces an
error and closes the obsolete stream; consumers must still clear their own
display/cache on a context boundary.

Unit tests cover same-session rotation, same-user relogin, distinct users,
unknown-token fallback, invalidation during a pending read, guard before
late response, and denied start. The real local SDK test keeps all R2.1
checks and adds two independent private watches, cancels one, confirms a
committed update reaches the other, signs out during a pending read, and
signs in to the same account again with a distinct session identifier.
The delayed synthetic result must never publish to the old stream.

## Not yet covered by this increment

The Riverpod operational provider cache (including previous AsyncValue
data), explicit selected congregation filtering, environment switch
generation and event ownership, UI-held forms and attachments are not
certified by the hub changes alone. R2.2-C/D/E must address those and
verify cross-environment and cross-user isolation. Do not declare R2.2
closed until all of its gates are approved. No hosted project operation
or migration in this increment. R2.3/R3 not started.
