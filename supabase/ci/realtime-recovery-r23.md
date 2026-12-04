# R2.3 — recovery and reconciliation

Baseline: a5aa1ca, R2.1/R2.2 homologated. Pinned dependencies:
supabase_flutter 2.18.3, supabase 2.16.5, realtime_client 2.13.2.
The SDK automatically rejoins on errors/timeouts; a definitively closed
channel is removed. Each owned slot now accepts a successful SDK rejoin
or replaces the channel after capped 5/10/20/40/60-second backoff, only
after confirming the old instance is no longer registered. Old callbacks
are retired before removal. Cancellation/logout/disposal cancel retries.
No global socket reset, public fallback, privilege/publication change,
or write replay. Every replacement uses the same private configuration.

Authenticated SELECT remains authoritative. Rejoin and transport errors
trigger reconciliation. A read started before a transport loss cannot
publish its late snapshot; logical read timeout is 25 seconds. Timed-out
HTTP requests are not forcibly canceled by Future.timeout. Reads can
recover on the next invalidation or periodic 10-second reconciliation.
The scoped Riverpod wrapper keeps the stream alive on transient validation
and read errors, verifies ownership before opening and before delivery,
and cancels retries when its environment/session lease is disposed.
No offline local data is substituted. Transport loss alone is not proof
that REST is unavailable; an authenticated successful read may be used.
No promise of an exact recovery time or delivery of missed CDC payloads.

Tests: deterministic retry/state tests, initial validation recovery,
timeout/late snapshot, context cancellation and a real disposable-stack
loopback TCP proxy that drops active sockets, rejects traffic, commits a
missed change, restores the link, verifies authenticated reconciliation,
subsequent live CDC, and an owned channel replacement. Existing R2.1/R2.2
tests remain mandatory. No hosted operation. R2.4+ and R3 not started.

Validation fix: forward TCP bytes explicitly through Socket.add/flush
(the Dart Socket consumer's generic type differs from its stream type).
Identify the remaining transport-only channel after cancelling the
snapshot watch, not by list order, and verify CDC after replacement.
