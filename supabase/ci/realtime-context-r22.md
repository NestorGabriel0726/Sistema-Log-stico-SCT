# R2.2-C/D — selected operational read context

Baseline R2.2-A/B: 58a28b7. Operational reads require explicit active
membership, matching SDK Auth session, selected environment and context
generation. Server RLS is unchanged. Catalog reads filter congregation_id
and event/detail dependent provider reads verify ownership. Pending reads
are checked before and after completion. Riverpod UI consumers use fresh-only
remote values on loading/error; local/demo behavior is unchanged.

Unit tests cover selection, account/session mismatch, generation/disposal
and previous AsyncValue suppression. The live disposable-stack test grants
a synthetic user two memberships and verifies catalog filtering, foreign
event rejection and a late read during an environment switch. It preserves
the accumulated R2.1 and R2.2-A/B checks.

No production operations or migrations. R2.2-E (held forms/attachments),
R2.3 and R3 not started. Homologation requires green workflows and review
of their logs; this document does not certify pending runs.
