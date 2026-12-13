# Remote smoke markers (synthetic only)

Use after hosted apply. Print only these PASS lines (or equivalents). Never log JWTs/keys.

## Auth (R6.6)
- `PASS: R6 remote Auth signup confirm login logout reentry`
- `PASS: R6 remote invitation email bind deny mismatch`
- `PASS: R6 remote revoke original JWT cannot mutate`

## RLS (R6.7)
- `PASS: R6 remote congregation isolation`
- `PASS: R6 remote captain finance deny`
- `PASS: R6 remote helper receipt read-only`

## Storage (R6.8)
- `PASS: R6 remote payment-receipts private upload digest`
- `PASS: R6 remote captain storage deny`
- `PASS: R6 remote helper storage read`

## Realtime / Beta (R6.9)
- `PASS: R6 remote realtime private_only enabled`
- `PASS: R6 remote anonymous public channel rejected`
- `PASS: R6 remote Push fail-closed defaults`

## Integrity
- `PASS: R6 remote migration count=83`
- `PASS: R6 remote M82/M83 versions present`
