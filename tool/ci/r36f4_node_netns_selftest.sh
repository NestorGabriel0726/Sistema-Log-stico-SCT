#!/usr/bin/env bash
# Local/CI self-test: effective hardened network isolation for Node 24.24.0 children.
# Proves UID drop, capability clear, no_new_privs, IPv4/IPv6 deny+loopback allow,
# unauthorized Unix socket deny, private relay dir/cleanup, and descendant reap.
# No PostgreSQL required. Fail-closed without sudo/unshare/setpriv.
set -euo pipefail
umask 077

ROOT="$(cd "$(dirname "$0")/../.." && pwd -P)"
ISOLATE="$ROOT/tool/ci/r36f4-driver-candidate/network-isolate-exec.py"
PROXY_MOD="$ROOT/tool/ci/r36f4-driver-candidate/netns-host-proxy.mjs"
NODE_BIN="${SCT_F4_NODE24_BIN:-}"
test -f "$ISOLATE"
test -f "$PROXY_MOD"
test -x "$ISOLATE" || chmod +x "$ISOLATE"
command -v setpriv >/dev/null
command -v unshare >/dev/null

if [[ -z "$NODE_BIN" ]]; then
  NODE_BIN="$("$ROOT/tool/ci/r36f4_node24_bootstrap.sh" "${RUNNER_TEMP:-/tmp}/sct-node24-selftest")"
fi
test -x "$NODE_BIN"
test "$("$NODE_BIN" --version)" = 'v24.24.0'

TMP="$(mktemp -d "${TMPDIR:-/tmp}/sct-f4-netns.XXXXXX")"
chmod 700 "$TMP"
DECOY_PID=""
ORPHAN_WRAPPER=""
cleanup() {
  if [[ -n "${ORPHAN_WRAPPER}" ]]; then kill -KILL "$ORPHAN_WRAPPER" 2>/dev/null || true; fi
  if [[ -n "${DECOY_PID}" ]]; then kill -KILL "$DECOY_PID" 2>/dev/null || true; fi
  rm -rf -- "$TMP"
}
trap cleanup EXIT

# Host-side decoy Unix socket under /tmp — must be invisible after netns remounts /tmp.
DECOY="/tmp/sct-f4-decoy-$$.sock"
rm -f -- "$DECOY"
python3 - "$DECOY" <<'PY' &
import os, socket, sys, time
path = sys.argv[1]
try:
    os.unlink(path)
except FileNotFoundError:
    pass
server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
server.bind(path)
os.chmod(path, 0o600)
server.listen(1)
while True:
    time.sleep(60)
PY
DECOY_PID=$!
for _ in $(seq 1 50); do
  [[ -S "$DECOY" ]] && break
  sleep 0.05
done
test -S "$DECOY"

cat > "$TMP/child.mjs" <<'JS'
import net from 'node:net';
import fs from 'node:fs';
import assert from 'node:assert/strict';

assert.equal(process.env.SCT_F4_NETNS, '1');
assert.equal(process.env.SCT_F4_HARDENED, '1');
assert.equal(process.versions.node, '24.24.0');
assert.notEqual(process.getuid(), 0);
assert.notEqual(process.getgid(), 0);

const status = fs.readFileSync('/proc/self/status', 'utf8');
const field = (name) => {
  const line = status.split('\n').find((l) => l.startsWith(name + ':'));
  assert.ok(line, name);
  return line.split(':')[1].trim();
};
assert.equal(field('NoNewPrivs'), '1');
assert.equal(field('CapEff'), '0000000000000000');
assert.equal(field('CapPrm'), '0000000000000000');
assert.equal(field('CapBnd'), '0000000000000000');
assert.equal(field('CapAmb'), '0000000000000000');
console.log('PASS: R3.6-F4 Node netns non-root uid/gid after privileged setup');
console.log('PASS: R3.6-F4 Node netns capabilities cleared including bounding set');
console.log('PASS: R3.6-F4 Node netns no_new_privs enforced');

function expectUnreachable(host, port, family, label) {
  return new Promise((resolve, reject) => {
    const socket = net.connect({ host, port, family });
    const done = (ok, detail) => {
      socket.destroy();
      if (ok) resolve(detail);
      else reject(Error(label + ':' + (detail || 'REACHABLE')));
    };
    socket.setTimeout(1000, () => done(false, 'TIMEOUT'));
    socket.once('connect', () => done(false, 'CONNECTED'));
    socket.once('error', (error) => {
      done(
        ['ENETUNREACH', 'EHOSTUNREACH', 'ECONNREFUSED', 'EINVAL', 'EADDRNOTAVAIL'].includes(error?.code),
        error?.code || 'ERROR',
      );
    });
  });
}

function expectLoopback(host, family, label) {
  return new Promise((resolve, reject) => {
    const server = net.createServer((socket) => socket.end('ok'));
    server.listen(0, host, () => {
      const { port } = server.address();
      const client = net.connect({ host, port, family }, () => {
        client.once('data', () => {
          client.end();
          server.close();
          resolve();
        });
      });
      client.once('error', (e) => {
        server.close();
        reject(Error(label + ':' + e.code));
      });
    });
    server.once('error', (e) => reject(Error(label + ':' + e.code)));
  });
}

await expectUnreachable('1.1.1.1', 443, 4, 'IPV4_EXT');
console.log('PASS: R3.6-F4 Node netns IPv4 external egress denied');
await expectUnreachable('2001:4860:4860::8888', 443, 6, 'IPV6_EXT');
console.log('PASS: R3.6-F4 Node netns IPv6 external egress denied');
await expectLoopback('127.0.0.1', 4, 'IPV4_LO');
console.log('PASS: R3.6-F4 Node netns IPv4 loopback allowed');
await expectLoopback('::1', 6, 'IPV6_LO');
console.log('PASS: R3.6-F4 Node netns IPv6 loopback allowed');

assert.deepEqual(fs.readdirSync('/tmp'), []);
await new Promise((resolve, reject) => {
  const socket = net.connect('/tmp/sct-f4-decoy.sock');
  socket.once('connect', () => {
    socket.destroy();
    reject(Error('DECOY_UNIX_CONNECTED'));
  });
  socket.once('error', (error) => {
    socket.destroy();
    if (['ENOENT', 'ECONNREFUSED', 'EACCES', 'EPERM'].includes(error?.code)) resolve();
    else reject(Error('DECOY_UNIX:' + (error?.code || 'ERROR')));
  });
});
await new Promise((resolve, reject) => {
  const socket = net.connect('\0sct-f4-host-abstract-should-miss');
  socket.once('connect', () => {
    socket.destroy();
    reject(Error('ABSTRACT_CONNECTED'));
  });
  socket.once('error', (error) => {
    socket.destroy();
    if (['ECONNREFUSED', 'ENOENT', 'EACCES', 'EPERM'].includes(error?.code)) resolve();
    else reject(Error('ABSTRACT_UNIX:' + (error?.code || 'ERROR')));
  });
});
console.log('PASS: R3.6-F4 Node netns unauthorized Unix sockets denied');
console.log('PASS: R3.6-F4 Node netns child loopback-only egress');
JS

sudo -n true
sudo -n unshare -n -m --kill-child=SIGTERM -- python3 "$ISOLATE" -- \
  "$NODE_BIN" --permission --allow-fs-read="$TMP" --allow-fs-read=/proc --allow-fs-read=/tmp "$TMP/child.mjs" \
  | tee "$TMP/out.log"

for marker in \
  'PASS: R3.6-F4 Node netns non-root uid/gid after privileged setup' \
  'PASS: R3.6-F4 Node netns capabilities cleared including bounding set' \
  'PASS: R3.6-F4 Node netns no_new_privs enforced' \
  'PASS: R3.6-F4 Node netns IPv4 external egress denied' \
  'PASS: R3.6-F4 Node netns IPv6 external egress denied' \
  'PASS: R3.6-F4 Node netns IPv4 loopback allowed' \
  'PASS: R3.6-F4 Node netns IPv6 loopback allowed' \
  'PASS: R3.6-F4 Node netns unauthorized Unix sockets denied' \
  'PASS: R3.6-F4 Node netns child loopback-only egress'
do
  test "$(grep -Fxc "$marker" "$TMP/out.log")" = 1
done

# Private relay directory permissions + verified cleanup (host proxy).
PROXY_IMPORT="$("$NODE_BIN" -e 'console.log(JSON.stringify("file://"+require("path").resolve(process.argv[1])))' "$PROXY_MOD")"
cat > "$TMP/proxy_probe.mjs" <<JS
import { createHostPgProxy } from ${PROXY_IMPORT};
import { statSync, existsSync } from 'node:fs';
const proxy = createHostPgProxy();
await proxy.ready();
const dir = statSync(proxy.dirPath);
const sock = statSync(proxy.sockPath);
if ((dir.mode & 0o777) !== 0o700) throw Error('DIR_MODE');
if ((sock.mode & 0o777) !== 0o600) throw Error('SOCK_MODE');
console.log('PASS: R3.6-F4 Node netns private relay socket directory permissions');
const dirPath = proxy.dirPath;
const sockPath = proxy.sockPath;
await proxy.close();
if (existsSync(sockPath) || existsSync(dirPath)) throw Error('CLEANUP');
console.log('PASS: R3.6-F4 Node netns relay socket cleanup verified');
JS
"$NODE_BIN" "$TMP/proxy_probe.mjs" | tee -a "$TMP/out.log"
test "$(grep -Fxc 'PASS: R3.6-F4 Node netns private relay socket directory permissions' "$TMP/out.log")" = 1
test "$(grep -Fxc 'PASS: R3.6-F4 Node netns relay socket cleanup verified' "$TMP/out.log")" = 1

# Descendant cleanup on cancel (hardened setpriv child + detached grandchild).
ORPHAN_MARKER="$TMP/orphan.pid"
cat > "$TMP/orphan_child.py" <<'PY'
import os, time
marker = os.environ["SCT_F4_ORPHAN_MARKER"]
grand = os.fork()
if grand == 0:
    os.setsid()
    time.sleep(60)
    os._exit(0)
with open(marker, "w", encoding="ascii") as handle:
    handle.write(str(grand))
while True:
    time.sleep(60)
PY

ISOLATE_PIDFILE="$TMP/isolate.pid"
sudo -n env SCT_F4_ORPHAN_MARKER="$ORPHAN_MARKER" SCT_F4_ISOLATE_PIDFILE="$ISOLATE_PIDFILE" \
  PATH="$PATH" HOME="$HOME" \
  unshare -n -m --kill-child=SIGTERM -- python3 "$ISOLATE" -- \
  python3 "$TMP/orphan_child.py" \
  >"$TMP/orphan.out" 2>"$TMP/orphan.err" &
ORPHAN_WRAPPER=$!
for _ in $(seq 1 100); do
  [[ -f "$ORPHAN_MARKER" && -f "$ISOLATE_PIDFILE" ]] && break
  sleep 0.05
done
test -f "$ORPHAN_MARKER"
test -f "$ISOLATE_PIDFILE"
GRAND_PID="$(cat "$ORPHAN_MARKER")"
ISOLATE_PID="$(cat "$ISOLATE_PIDFILE")"
test -d "/proc/$GRAND_PID"
test -d "/proc/$ISOLATE_PID"
# Isolate runs as root inside sudo/unshare — signal it with sudo (TERM then KILL),
# matching the bridge stop() pattern so the supervisor can reap setsid grandchildren.
sudo -n kill -TERM "$ISOLATE_PID" 2>/dev/null || true
for _ in $(seq 1 100); do
  if ! sudo -n kill -0 "$ISOLATE_PID" 2>/dev/null; then break; fi
  sleep 0.05
done
sudo -n kill -KILL "$ISOLATE_PID" 2>/dev/null || true
sudo -n kill -KILL "$ORPHAN_WRAPPER" 2>/dev/null || true
wait "$ORPHAN_WRAPPER" 2>/dev/null || true
ORPHAN_WRAPPER=""
for _ in $(seq 1 100); do
  if [[ ! -d "/proc/$GRAND_PID" ]]; then break; fi
  sleep 0.05
done
if [[ -d "/proc/$GRAND_PID" ]]; then
  sudo -n kill -KILL "$GRAND_PID" 2>/dev/null || true
  echo 'FAIL: orphan grandchild remained after isolate cancel' >&2
  exit 1
fi
# No residual listeners/sockets from the cancelled tree in the host namespace.
! ss -ltnp 2>/dev/null | grep -F "pid=$GRAND_PID" >/dev/null || { echo 'FAIL: residual listener'; >&2; exit 1; }
echo 'PASS: R3.6-F4 Node netns descendant cleanup on cancel' | tee -a "$TMP/out.log"
test "$(grep -Fxc 'PASS: R3.6-F4 Node netns descendant cleanup on cancel' "$TMP/out.log")" = 1

kill -KILL "$DECOY_PID" 2>/dev/null || true
wait "$DECOY_PID" 2>/dev/null || true
DECOY_PID=""
rm -f -- "$DECOY"

echo 'PASS: R3.6-F4 Node effective network isolation self-test (disposable netns; no PostgreSQL)'
echo 'PASS: R3.6-F4 Node netns hardening gates complete'
