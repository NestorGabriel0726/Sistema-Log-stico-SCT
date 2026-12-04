# R2.5 — financial dependency synchronization

Baseline 03694b5, R2.1–R2.4 homologated. Existing published parents
trigger authenticated rereads of passages and payment destinations. No
new publication, privilege, policy or hosted change. Receipt metadata
is not published and is read only for the selected payment while a
consumer is subscribed, with the existing periodic ten-second attempt
and explicit refresh after an upload. No attachment bytes or signed URLs
are cached by the stream. Private storage access and session leases
remain authoritative.

Financial reads validate the current event and the existing
view_financial_data permission RPC before opening and before delivery;
denied reads are errors, not zero balances. The Dashboard compares
each passage's locally calculated expected and received cents against
the existing security-invoker summary view. Inconsistent data is not
shown as a valid total; reconciliation retries. This is eventual
consistency, not a multi-query atomic snapshot. Payments are counted
once, allocations are destinations, voided records stay in history.
No replay of mutations or client-side attachment deletion.

Live tests extend the existing two-account fixture using authenticated
record/reconcile/void RPCs and actual private Storage upload/download.
They verify Pix/cash, dates, receipt metadata synchronization, voided
history, Dashboard parity and selected environment/role denial.
Permission hydration and dynamic access UI remain R2.6. No R3 work.
