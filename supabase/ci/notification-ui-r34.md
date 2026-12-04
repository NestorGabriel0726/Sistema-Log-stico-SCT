# R3.4 notification presentation — candidate

Baseline 08da8d0. The bell is present on the authenticated environment hub,
events catalog and remote event detail; no local/demo fallback. The center
is a navigator-owned screen, bounded to 760 logical pixels, with light/dark
theme, accessible labels, loading/error/empty states, 20-item history pages
and explicit read actions. No optimistic state. It watches the R3.3 providers
and binds the screen to the originating repository lease. Scope retirement
hides previous data; the R2 UI boundary replaces the navigator.

Contextual navigation first re-reads the notification via R3.3, then uses
the existing scoped events repository to verify the event is still visible
and not archived; it checks the same lease again before navigating through
the existing router. ACCESS notices have no event action. No payload URLs,
role inference, new RLS, RPC, publication, hosted changes, device or Push work.

Acceptance requires Flutter widget/unit tests, live SDK navigation checks,
full R1/R2/R3 regression workflows and exact commit verification. Not yet
homologated.

Tests: three navigation/pagination unit scenarios, three widget scenarios (mobile read actions, wide dark history/error, local/retired lease), and live R3.4 navigation marker required in the existing R3.3 integration. Full execution pending.

The environment hub uses its existing enterLocalOperations flow before routing to the authorized event, sharing the same action with the existing operational entry button. No router bypass.
