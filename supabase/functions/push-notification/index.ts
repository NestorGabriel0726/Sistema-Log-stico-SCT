// R3.6-D: external HTTP entry point intentionally disabled. The simulated
// worker runs only through an explicit restricted internal invocation.
// Never parse, log, forward or accept a webhook payload as authorization.
Deno.serve(() => new Response(JSON.stringify({ ok: false, reason: 'PUSH_DISABLED' }), {
  status: 503, headers: { 'content-type': 'application/json', 'cache-control': 'no-store' },
}));
