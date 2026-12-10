#!/usr/bin/env bash
# Local/CI self-test: effective network isolation for Node 24.24.0 children.
# No PostgreSQL required. Fail-closed if sudo unshare or loopback bootstrap is unavailable.
set -euo pipefail
umask 077

ROOT="$(cd "$(dirname "$0")/../.." && pwd -P)"
ISOLATE="$ROOT/tool/ci/r36f4-driver-candidate/network-isolate-exec.py"
NODE_BIN="${SCT_F4_NODE24_BIN:-}"
test -f "$ISOLATE"
test -x "$ISOLATE" || chmod +x "$ISOLATE"

if [[ -z "$NODE_BIN" ]]; then
  NODE_BIN="$("$ROOT/tool/ci/r36f4_node24_bootstrap.sh" "${RUNNER_TEMP:-/tmp}/sct-node24-selftest")"
fi
test -x "$NODE_BIN"
test "$("$NODE_BIN" --version)" = 'v24.24.0'

TMP="$(mktemp -d "${TMPDIR:-/tmp}/sct-f4-netns.XXXXXX")"
trap 'rm -rf -- "$TMP"' EXIT
cat > "$TMP/child.mjs" <<'JS'
import net from 'node:net';
import assert from 'node:assert/strict';
assert.equal(process.env.SCT_F4_NETNS, '1');
assert.equal(process.versions.node, '24.24.0');
await new Promise((resolve, reject) => {
  const socket = net.connect({ host: '1.1.1.1', port: 443, family: 4 });
  const done = (ok, detail) => {
    socket.destroy();
    if (ok) resolve();
    else reject(Error(detail || 'EXTERNAL_REACHABLE'));
  };
  socket.setTimeout(1000, () => done(false, 'EXTERNAL_TIMEOUT'));
  socket.once('connect', () => done(false, 'EXTERNAL_CONNECTED'));
  socket.once('error', (error) => {
    done(['ENETUNREACH', 'EHOSTUNREACH', 'ECONNREFUSED'].includes(error?.code), error?.code || 'EXTERNAL_ERROR');
  });
});
// Loopback must remain usable inside the namespace.
await new Promise((resolve, reject) => {
  const server = net.createServer((socket) => socket.end('ok'));
  server.listen(0, '127.0.0.1', () => {
    const { port } = server.address();
    const client = net.connect({ host: '127.0.0.1', port }, () => {
      client.once('data', () => {
        client.end();
        server.close();
        resolve();
      });
    });
    client.once('error', reject);
  });
  server.once('error', reject);
});
console.log('PASS: R3.6-F4 Node netns child loopback-only egress');
JS

# Must fail without isolation helper if we somehow had a default route; prove sudo+unshare path.
sudo -n true
sudo -n unshare -n -- python3 "$ISOLATE" -- \
  "$NODE_BIN" --permission --allow-fs-read="$TMP" "$TMP/child.mjs" \
  | tee "$TMP/out.log"
test "$(grep -Fxc 'PASS: R3.6-F4 Node netns child loopback-only egress' "$TMP/out.log")" = 1
echo 'PASS: R3.6-F4 Node effective network isolation self-test (disposable netns; no PostgreSQL)'
