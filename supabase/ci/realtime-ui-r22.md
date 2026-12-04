# R2.2-E — transient UI context isolation

Baseline: R2.2-C/D at 019a703. The remote operational context owns a
UI epoch; replacing it replaces the MaterialApp router, Navigator, route
stack, dialogs, sheets, and transient form state. Same-session token
rotation retains the epoch. Stale widget continuations are checked
before further actions and publishing results. Receipt operations verify
the selected environment and payment/event relation and recheck the
captured context between upload and metadata, including uncertain
responses. Remote receipt previews do not retain their decoded image in
the Flutter image cache. Allocation busy locks and invite links are
context-specific.

Already-issued server writes cannot be rolled back by closing UI; RLS
remains authoritative. Native OS dialogs already launched and files
already exported cannot be revoked by Flutter. Old callbacks must not
start new writes or show their results in a new context; any uncertain
upload is left for authorized reconciliation, not deleted by a new user.
No migrations, production operations, or R2.3/R3.

Verification: widget tests exercise the actual TransportApp with a
controlled router and scope; unit tests cover stale receipt context.
All prior database and live transport checks remain mandatory.

Native PDF layout callbacks also recheck the UI lifetime before returning bytes.

Validation correction: the receipt PDF preview shows the filename twice
(toolbar and metadata). The positive control checks both occurrences and
the modal; the negative control requires complete removal, including
offstage widgets. No security assertion was relaxed. The test continues
using the project's existing Material SDK; migrating Material APIs or
changing dependencies is outside this increment.

The date-picker callbacks additionally check the specific BuildContext
that was used to launch the dialog, not just the enclosing State lifetime.
