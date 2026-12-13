#!/usr/bin/env bash
# Local/CI self-test: effective hardened network isolation for Node 24.24.0 children.
# Proves UID drop, capability clear, no_new_privs, IPv4/IPv6 deny+loopback allow,
# unauthorized Unix socket deny (pathname + abstract; /tmp + /run + /var/run),
# private relay dir/cleanup, bridge-path descendant reap, fail-closed residuals,
# exclusive atomic stage dirs (concurrent + bridge reclaim after SIGKILL),
# operation↔staging binding and targeted acquire/ready/publish/reclaim failure proofs.
# Isolation limit: only /tmp|/run|/var/run are covered; /var/tmp stages stay host-visible
# for per-operation publish/reclaim — disposable CI isolation, not absolute production isolation.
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
# Host-visible state outside the netns /tmp|/run covers.
HOST_STATE="$(mktemp -d /var/tmp/sct-f4-netns-host.XXXXXX)"
chmod 700 "$HOST_STATE"

DECOY_PID=""
SIBLING_PID=""
RUN_DECOY_PID=""
ABSTRACT_PID=""
ORPHAN_WRAPPER=""
FAILCLOSED_WRAPPER=""
STAGE_WRAP_A=""
STAGE_WRAP_B=""
STAGE_WRAP_K=""
cleanup() {
  if [[ -n "${ORPHAN_WRAPPER}" ]]; then kill -KILL "$ORPHAN_WRAPPER" 2>/dev/null || true; fi
  if [[ -n "${FAILCLOSED_WRAPPER}" ]]; then kill -KILL "$FAILCLOSED_WRAPPER" 2>/dev/null || true; fi
  if [[ -n "${STAGE_WRAP_A}" ]]; then kill -KILL "$STAGE_WRAP_A" 2>/dev/null || true; fi
  if [[ -n "${STAGE_WRAP_B}" ]]; then kill -KILL "$STAGE_WRAP_B" 2>/dev/null || true; fi
  if [[ -n "${STAGE_WRAP_K}" ]]; then kill -KILL "$STAGE_WRAP_K" 2>/dev/null || true; fi
  if [[ -n "${DECOY_PID}" ]]; then kill -KILL "$DECOY_PID" 2>/dev/null || true; fi
  if [[ -n "${SIBLING_PID}" ]]; then kill -KILL "$SIBLING_PID" 2>/dev/null || true; fi
  if [[ -n "${RUN_DECOY_PID}" ]]; then sudo -n kill -KILL "$RUN_DECOY_PID" 2>/dev/null || true; fi
  if [[ -n "${ABSTRACT_PID}" ]]; then kill -KILL "$ABSTRACT_PID" 2>/dev/null || true; fi
  # Reap orphaned sudo children that may have been reparented after sudo was killed.
  sudo -n pkill -9 -f 'python3 - /run/sct-f4-audit/decoy.sock' 2>/dev/null || true
  sudo -n pkill -9 -f "$HOST_STATE/stage_hold.py" 2>/dev/null || true
  sudo -n rm -rf -- /run/sct-f4-audit 2>/dev/null || true
  # Best-effort sweep of any leaked exclusive stages from this host-state publish list.
  for pub in "$HOST_STATE"/stage-*.path; do
    if [[ -f "$pub" ]]; then
      staged="$(tr -d '[:space:]' <"$pub" 2>/dev/null || true)"
      if [[ "$staged" == /var/tmp/sct-f4-stage-* ]]; then
        sudo -n rm -rf -- "$staged" 2>/dev/null || true
      fi
    fi
  done
  rm -rf -- "$TMP" "$HOST_STATE" 2>/dev/null || true
}
trap cleanup EXIT

sudo -n true

# ---------------------------------------------------------------------------
# 1) Pathname decoy under /tmp — same path for host positive + netns negative
# ---------------------------------------------------------------------------
DECOY="/tmp/sct-f4-decoy-$$.sock"
rm -f -- "$DECOY"
# Redirect stdio so background listeners cannot keep a pipeline (selftest | tee) open.
python3 - "$DECOY" <<'PY' >/dev/null 2>&1 &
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
    try:
        conn, _ = server.accept()
        conn.sendall(b"DECOY_OK")
        conn.close()
    except Exception:
        time.sleep(0.05)
PY
DECOY_PID=$!
for _ in $(seq 1 50); do
  [[ -S "$DECOY" ]] && break
  sleep 0.05
done
test -S "$DECOY"

# Positive control: host must connect to the exact decoy path.
python3 - "$DECOY" <<'PY'
import socket, sys
path = sys.argv[1]
sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
sock.settimeout(2)
sock.connect(path)
data = sock.recv(64)
sock.close()
if data != b"DECOY_OK":
    raise SystemExit("HOST_DECOY_POSITIVE")
print("PASS: R3.6-F4 Node netns host pathname decoy Unix socket reachable")
PY

# ---------------------------------------------------------------------------
# 2) Real abstract Unix listener — host positive + netns negative
# ---------------------------------------------------------------------------
ABSTRACT_NAME="sct-f4-abs-$$"
ABSTRACT_READY="$HOST_STATE/abstract.ready"
rm -f -- "$ABSTRACT_READY"
python3 - "$ABSTRACT_NAME" "$ABSTRACT_READY" <<'PY' >/dev/null 2>&1 &
import os, socket, sys, time
name = sys.argv[1]
ready = sys.argv[2]
server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
server.bind("\0" + name)
server.listen(1)
with open(ready, "w", encoding="ascii") as handle:
    handle.write("1")
    handle.flush()
    os.fsync(handle.fileno())
while True:
    try:
        conn, _ = server.accept()
        conn.sendall(b"ABS_OK")
        conn.close()
    except Exception:
        time.sleep(0.05)
PY
ABSTRACT_PID=$!
for _ in $(seq 1 50); do
  [[ -f "$ABSTRACT_READY" ]] && break
  sleep 0.05
done
test -f "$ABSTRACT_READY"
python3 - "$ABSTRACT_NAME" <<'PY'
import socket, sys
name = sys.argv[1]
sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
sock.settimeout(2)
sock.connect("\0" + name)
data = sock.recv(64)
sock.close()
if data != b"ABS_OK":
    raise SystemExit("HOST_ABSTRACT_POSITIVE")
print("PASS: R3.6-F4 Node netns host abstract Unix socket reachable")
PY

# ---------------------------------------------------------------------------
# 3) Pathname decoys under /run and /var/run (beyond /tmp-only coverage)
# ---------------------------------------------------------------------------
sudo -n rm -rf -- /run/sct-f4-audit
sudo -n mkdir -p /run/sct-f4-audit
sudo -n chmod 755 /run/sct-f4-audit
RUN_DECOY="/run/sct-f4-audit/decoy.sock"
# /var/run is usually a symlink to /run; use an explicit path for the negative probe.
VAR_RUN_DECOY="/var/run/sct-f4-audit/decoy.sock"
sudo -n python3 - "$RUN_DECOY" <<'PY' >/dev/null 2>&1 &
import os, socket, sys, time
path = sys.argv[1]
try:
    os.unlink(path)
except FileNotFoundError:
    pass
server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
server.bind(path)
os.chmod(path, 0o666)
server.listen(1)
while True:
    try:
        conn, _ = server.accept()
        conn.sendall(b"RUN_OK")
        conn.close()
    except Exception:
        time.sleep(0.05)
PY
RUN_DECOY_PID=$!
for _ in $(seq 1 50); do
  [[ -S "$RUN_DECOY" ]] && break
  sleep 0.05
done
test -S "$RUN_DECOY"
# Host positive against /run (and /var/run when it resolves to the same inode).
python3 - "$RUN_DECOY" "$VAR_RUN_DECOY" <<'PY'
import os, socket, sys
for path in sys.argv[1:]:
    if not os.path.exists(path) and not os.path.lexists(path):
        # /var/run may be a symlink; require the /run listener at minimum.
        if path.startswith("/var/run/"):
            continue
        raise SystemExit("RUN_DECOY_MISSING")
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    sock.settimeout(2)
    sock.connect(path)
    data = sock.recv(64)
    sock.close()
    if data != b"RUN_OK":
        raise SystemExit("HOST_RUN_DECOY_POSITIVE")
print("PASS: R3.6-F4 Node netns host /run Unix decoy socket reachable")
PY

# Sibling socket beside a preserved regular file must not reappear via preserve mounts.
PRESERVE_SIBLING_SOCK="$TMP/sibling-decoy.sock"
python3 - "$PRESERVE_SIBLING_SOCK" <<'PY' >/dev/null 2>&1 &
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
SIBLING_PID=$!
for _ in $(seq 1 50); do
  [[ -S "$PRESERVE_SIBLING_SOCK" ]] && break
  sleep 0.05
done
test -S "$PRESERVE_SIBLING_SOCK"

cat > "$TMP/child.mjs" <<JS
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
  const line = status.split('\\n').find((l) => l.startsWith(name + ':'));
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

function expectUnixDenied(pathOrAbstract, label) {
  return new Promise((resolve, reject) => {
    const socket = net.connect(pathOrAbstract);
    socket.once('connect', () => {
      socket.destroy();
      reject(Error(label + ':CONNECTED'));
    });
    socket.once('error', (error) => {
      socket.destroy();
      if (['ENOENT', 'ECONNREFUSED', 'EACCES', 'EPERM'].includes(error?.code)) resolve(error.code);
      else reject(Error(label + ':' + (error?.code || 'ERROR')));
    });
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
const runEntries = fs.readdirSync('/run').sort();
// Empty tmpfs cover may still expose util-linux's /run/mount; forbid host audit trees.
for (const name of runEntries) {
  assert.ok(name === 'mount' || name.startsWith('sct-f4-'), 'unexpected /run entry ' + name);
}
assert.ok(!runEntries.includes('sct-f4-audit'));
assert.ok(runEntries.includes('sct-f4-relay'));
assert.ok(runEntries.includes('sct-f4-preserve'));
assert.equal(fs.readdirSync('/run/sct-f4-relay').length, 0);
// Preserve mount must not re-expose the sibling host Unix socket beside the staged file.
const preserveRoot = '/run/sct-f4-preserve';
for (const entry of fs.readdirSync(preserveRoot)) {
  const full = preserveRoot + '/' + entry;
  const st = fs.lstatSync(full);
  assert.ok(st.isFile() || st.isDirectory(), 'preserve special node ' + entry);
  if (st.isDirectory()) {
    for (const nested of fs.readdirSync(full)) {
      assert.notEqual(nested, 'sibling-decoy.sock');
      assert.ok(!nested.endsWith('.sock'), 'preserve leaked socket ' + nested);
    }
  } else {
    assert.ok(!entry.endsWith('.sock'), 'preserve leaked socket file ' + entry);
  }
}

const decoy = process.env.SCT_F4_DECOY_SOCK;
assert.equal(typeof decoy, 'string');
assert.ok(decoy.length > 0);
const sibling = process.env.SCT_F4_SIBLING_SOCK;
assert.equal(typeof sibling, 'string');
assert.ok(sibling.length > 0);
await expectUnixDenied(decoy, 'DECOY_UNIX');
await expectUnixDenied('/run/sct-f4-audit/decoy.sock', 'RUN_DECOY_UNIX');
await expectUnixDenied('/var/run/sct-f4-audit/decoy.sock', 'VAR_RUN_DECOY_UNIX');
await expectUnixDenied(sibling, 'SIBLING_DECOY_UNIX');
const abstractName = process.env.SCT_F4_ABSTRACT_NAME;
assert.equal(typeof abstractName, 'string');
assert.ok(abstractName.length > 0);
await expectUnixDenied('\\0' + abstractName, 'ABSTRACT_UNIX');
console.log('PASS: R3.6-F4 Node netns unauthorized Unix sockets denied');
console.log('PASS: R3.6-F4 Node netns child loopback-only egress');
JS

# Same supervise→unshare shape as the real bridge (net + mount + pid).
# sudo VAR=value keeps the supervise python as the direct signalable child (no env(1) wrapper).
sudo -n SCT_F4_DECOY_SOCK="$DECOY" SCT_F4_SIBLING_SOCK="$PRESERVE_SIBLING_SOCK" \
  SCT_F4_ABSTRACT_NAME="$ABSTRACT_NAME" \
  PATH="$PATH" HOME="$HOME" \
  python3 "$ISOLATE" --supervise -- \
  "$NODE_BIN" --permission --allow-fs-read=/proc --allow-fs-read=/tmp --allow-fs-read=/run \
  --allow-fs-read=/run/sct-f4-preserve --allow-fs-read=/run/sct-f4-relay \
  "$TMP/child.mjs" \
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

# Private relay directory permissions + verified cleanup (host proxy under /var/tmp).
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
if (!proxy.dirPath.startsWith('/var/tmp/')) throw Error('RELAY_NOT_VARTMP');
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

# ---------------------------------------------------------------------------
# 4) Descendant cleanup via the same cancel path as transport-bridge-node stop()
#    (SIGTERM then SIGKILL on the sudo/unshare wrapper — not sudo kill of isolate)
# ---------------------------------------------------------------------------
ORPHAN_MARKER="$HOST_STATE/orphan.alive"
# Host-visible holders of a path kept open inside the PID namespace (NSpid is ns-local with --mount-proc).
holders_of() {
  local target="$1" pid fd link
  for fd in /proc/[0-9]*/fd/*; do
    link="$(readlink "$fd" 2>/dev/null || true)"
    if [[ "$link" == "$target" ]]; then
      pid="${fd#/proc/}"
      pid="${pid%%/*}"
      printf '%s\n' "$pid"
    fi
  done 2>/dev/null | sort -u
}

cat > "$HOST_STATE/orphan_child.py" <<'PY'
import os, time
marker = os.environ["SCT_F4_ORPHAN_MARKER"]
grand = os.fork()
if grand == 0:
    os.setsid()
    # Keep the marker file open so the host can resolve our host-visible PID via /proc/*/fd.
    fd = os.open(marker, os.O_CREAT | os.O_RDWR | os.O_TRUNC, 0o600)
    os.write(fd, b"alive\n")
    os.fsync(fd)
    while True:
        time.sleep(60)
while True:
    time.sleep(60)
PY

# Bridge-equivalent spawn: sudo is the process Node would c.kill(); supervise is sudo's child.
sudo -n SCT_F4_ORPHAN_MARKER="$ORPHAN_MARKER" \
  PATH="$PATH" HOME="$HOME" \
  python3 "$ISOLATE" --supervise -- \
  python3 "$HOST_STATE/orphan_child.py" \
  >"$TMP/orphan.out" 2>"$TMP/orphan.err" &
ORPHAN_WRAPPER=$!
GRAND_HOST_PID=""
for _ in $(seq 1 100); do
  mapfile -t HOLDERS < <(holders_of "$ORPHAN_MARKER" || true)
  if [[ ${#HOLDERS[@]} -ge 1 ]]; then
    GRAND_HOST_PID="${HOLDERS[0]}"
    break
  fi
  sleep 0.05
done
[[ -n "$GRAND_HOST_PID" ]]
[[ "$GRAND_HOST_PID" =~ ^[1-9][0-9]*$ ]]
test -d "/proc/$GRAND_HOST_PID"
test -d "/proc/$ORPHAN_WRAPPER"
# Must not confuse the sudo wrapper with the setsid grandchild.
[[ "$GRAND_HOST_PID" != "$ORPHAN_WRAPPER" ]]

# Exact bridge stop() sequence against the sudo wrapper (TERM, then KILL after ~250ms).
kill -TERM "$ORPHAN_WRAPPER" 2>/dev/null || true
sleep 0.25
kill -KILL "$ORPHAN_WRAPPER" 2>/dev/null || true
wait "$ORPHAN_WRAPPER" 2>/dev/null || true
ORPHAN_WRAPPER=""

# Fail-closed: grandchild must be gone. Do not kill leftovers and still PASS.
for _ in $(seq 1 100); do
  if [[ ! -d "/proc/$GRAND_HOST_PID" ]]; then break; fi
  sleep 0.05
done
if [[ -d "/proc/$GRAND_HOST_PID" ]]; then
  echo "FAIL: residual orphan host-pid $GRAND_HOST_PID after bridge-path cancel" >&2
  exit 1
fi
mapfile -t HOLDERS < <(holders_of "$ORPHAN_MARKER" || true)
if [[ ${#HOLDERS[@]} -ne 0 ]]; then
  echo "FAIL: residual marker holders after bridge-path cancel: ${HOLDERS[*]}" >&2
  exit 1
fi
if ss -ltnp 2>/dev/null | grep -E "pid=$GRAND_HOST_PID([^0-9]|$)" >/dev/null; then
  echo 'FAIL: residual listener after bridge-path cancel' >&2
  exit 1
fi
echo 'PASS: R3.6-F4 Node netns descendant cleanup on cancel' | tee -a "$TMP/out.log"
test "$(grep -Fxc 'PASS: R3.6-F4 Node netns descendant cleanup on cancel' "$TMP/out.log")" = 1

# ---------------------------------------------------------------------------
# 5) Residual detection must fail the isolate (fail-closed) — not succeed
# ---------------------------------------------------------------------------
FAILCLOSED_MARKER="$HOST_STATE/failclosed.alive"
cat > "$HOST_STATE/exit_with_orphan.py" <<'PY'
import os, time
marker = os.environ["SCT_F4_ORPHAN_MARKER"]
if os.fork() == 0:
    os.setsid()
    fd = os.open(marker, os.O_CREAT | os.O_RDWR | os.O_TRUNC, 0o600)
    os.write(fd, b"alive\n")
    os.fsync(fd)
    while True:
        time.sleep(60)
# Brief settle so the setsid grandchild is observable by the subreaper before exit.
time.sleep(0.2)
os._exit(0)
PY
set +e
sudo -n SCT_F4_ORPHAN_MARKER="$FAILCLOSED_MARKER" PATH="$PATH" HOME="$HOME" \
  python3 "$ISOLATE" --supervise -- \
  python3 "$HOST_STATE/exit_with_orphan.py" \
  >"$TMP/failclosed.out" 2>"$TMP/failclosed.err"
FAILCLOSED_RC=$?
set -e
if [[ "$FAILCLOSED_RC" -eq 0 ]]; then
  echo 'FAIL: isolate succeeded despite residual descendant' >&2
  exit 1
fi
grep -Fq 'NETNS_ORPHAN_RESIDUAL' "$TMP/failclosed.err" \
  || grep -Fq 'NETNS_ORPHAN_RESIDUAL' "$TMP/failclosed.out" \
  || { echo 'FAIL: missing NETNS_ORPHAN_RESIDUAL marker on residual failure' >&2; cat "$TMP/failclosed.err" >&2; exit 1; }
# After fail-closed teardown, no process may still hold the marker open.
mapfile -t HOLDERS < <(holders_of "$FAILCLOSED_MARKER" || true)
if [[ ${#HOLDERS[@]} -ne 0 ]]; then
  echo "FAIL: residual marker holders after fail-closed isolate: ${HOLDERS[*]}" >&2
  exit 1
fi
echo 'PASS: R3.6-F4 Node netns residual detection fail-closed' | tee -a "$TMP/out.log"

# ---------------------------------------------------------------------------
# Exclusive stage dirs: concurrent isolation + external cleanup verification
# ---------------------------------------------------------------------------
cat > "$HOST_STATE/stage_hold.py" <<'PY'
import os, time
token = os.environ["SCT_F4_STAGE_TOKEN"]
# Stage lives on the shared /var/tmp host path; record our token inside it.
stage = os.environ["SCT_F4_STAGE_DIR"]
marker = os.path.join(stage, "preserve", "token")
with open(marker, "w", encoding="ascii") as handle:
    handle.write(token)
    handle.flush()
    os.fsync(handle.fileno())
while True:
    time.sleep(60)
PY

STAGE_PUB_A="$HOST_STATE/stage-a.path"
STAGE_PUB_B="$HOST_STATE/stage-b.path"
rm -f -- "$STAGE_PUB_A" "$STAGE_PUB_B"
sudo -n SCT_F4_STAGE_PUBLISH="$STAGE_PUB_A" SCT_F4_STAGE_TOKEN=A \
  PATH="$PATH" HOME="$HOME" \
  python3 "$ISOLATE" --supervise -- \
  python3 "$HOST_STATE/stage_hold.py" \
  >"$TMP/stage-a.out" 2>"$TMP/stage-a.err" &
STAGE_WRAP_A=$!
sudo -n SCT_F4_STAGE_PUBLISH="$STAGE_PUB_B" SCT_F4_STAGE_TOKEN=B \
  PATH="$PATH" HOME="$HOME" \
  python3 "$ISOLATE" --supervise -- \
  python3 "$HOST_STATE/stage_hold.py" \
  >"$TMP/stage-b.out" 2>"$TMP/stage-b.err" &
STAGE_WRAP_B=$!
for _ in $(seq 1 100); do
  [[ -f "$STAGE_PUB_A" && -f "$STAGE_PUB_B" ]] && break
  sleep 0.05
done
test -f "$STAGE_PUB_A"
test -f "$STAGE_PUB_B"
STAGE_A="$(tr -d '[:space:]' <"$STAGE_PUB_A")"
STAGE_B="$(tr -d '[:space:]' <"$STAGE_PUB_B")"
[[ "$STAGE_A" == /var/tmp/sct-f4-stage-* ]]
[[ "$STAGE_B" == /var/tmp/sct-f4-stage-* ]]
[[ "$STAGE_A" != "$STAGE_B" ]]
test -d "$STAGE_A"
test -d "$STAGE_B"
# Wait for each isolated child to stamp its own preserve token (identity per op).
for _ in $(seq 1 100); do
  if [[ -f "$STAGE_A/preserve/token" && -f "$STAGE_B/preserve/token" ]]; then
    break
  fi
  sleep 0.05
done
# Distinct operations must not share or cross-remove stage trees while both run.
test -f "$STAGE_A/preserve/token"
test -f "$STAGE_B/preserve/token"
test "$(cat "$STAGE_A/preserve/token")" = A
test "$(cat "$STAGE_B/preserve/token")" = B
[[ ! -e "$STAGE_A/preserve/token-b" ]]
# Isolation limit (documented): stage under /var/tmp stays host-visible so an
# external supervisor can publish/cleanup; only /tmp|/run|/var/run are covered.
# Preserve copies never reify sockets/symlinks from covered trees.
test -d "$STAGE_A/preserve"
test -d "$STAGE_B/preserve"
# Bridge-path cancel (TERM then KILL) — supervise must remove its own stage only.
kill -TERM "$STAGE_WRAP_A" 2>/dev/null || true
sleep 0.25
kill -KILL "$STAGE_WRAP_A" 2>/dev/null || true
wait "$STAGE_WRAP_A" 2>/dev/null || true
STAGE_WRAP_A=""
for _ in $(seq 1 100); do
  if [[ ! -e "$STAGE_A" ]]; then break; fi
  sleep 0.05
done
if [[ -e "$STAGE_A" ]]; then
  echo "FAIL: stage A remained after supervise cancel: $STAGE_A" >&2
  exit 1
fi
# Peer stage B must survive A's cleanup (no cross-removal).
test -d "$STAGE_B"
test "$(cat "$STAGE_B/preserve/token")" = B
kill -TERM "$STAGE_WRAP_B" 2>/dev/null || true
sleep 0.25
kill -KILL "$STAGE_WRAP_B" 2>/dev/null || true
wait "$STAGE_WRAP_B" 2>/dev/null || true
STAGE_WRAP_B=""
for _ in $(seq 1 100); do
  if [[ ! -e "$STAGE_B" ]]; then break; fi
  sleep 0.05
done
if [[ -e "$STAGE_B" ]]; then
  echo "FAIL: stage B remained after supervise cancel: $STAGE_B" >&2
  exit 1
fi
echo 'PASS: R3.6-F4 Node netns exclusive stage dirs concurrent isolation' | tee -a "$TMP/out.log"

# SIGKILL of sudo skips supervise finally — reclaim must use the same bridge/harness
# createOperationStage().reclaimSync() path (no manual rm in this proof).
STAGE_HOLD_PY="$HOST_STATE/stage_hold.py"
PROXY_MOD_ABS="$(cd "$ROOT/tool/ci/r36f4-driver-candidate" && pwd -P)/netns-host-proxy.mjs"
STAGE_RESULT="$HOST_STATE/sigkill-reclaim.json"
rm -f -- "$STAGE_RESULT"
cat > "$HOST_STATE/bridge_sigkill_reclaim.mjs" <<JS
import {spawn} from 'node:child_process';
import {existsSync,writeFileSync} from 'node:fs';
import {createOperationStage,isolatePythonPath} from '${PROXY_MOD_ABS}';
const hold=process.env.SCT_F4_STAGE_HOLD;
const resultPath=process.env.SCT_F4_STAGE_RESULT;
if(typeof hold!=='string'||hold.length===0){console.error('NO_HOLD');process.exit(2);}
const stage=createOperationStage();
const isolate=isolatePythonPath();
// sudo argv assignments (publish + op binding) survive env_reset — same as real bridge.
const child=spawn('sudo',['-n',...stage.sudoAssigns,'SCT_F4_STAGE_TOKEN=K','PATH='+process.env.PATH,'HOME='+(process.env.HOME||'/var/tmp'),'python3',isolate,'--supervise','--','python3',hold],{
 env:{PATH:process.env.PATH,HOME:process.env.HOME,LC_ALL:'C'},
 stdio:['ignore','ignore','ignore']
});
let published='';
for(let i=0;i<100;i++){
 published=stage.readPublished();
 if(published)break;
 await new Promise(r=>setTimeout(r,50));
}
if(!published||!existsSync(published)||published!==stage.expectedStage){
 try{stage.reclaimSync();}catch{}
 writeFileSync(resultPath,JSON.stringify({ok:false,reason:'PUBLISH',published,expected:stage.expectedStage}));
 process.exit(1);
}
// Abrupt SIGKILL of the sudo wrapper — supervise finally does not run.
try{child.kill('SIGKILL');}catch{}
await new Promise(resolve=>child.once('close',resolve));
// Stage must still exist before reclaim (proves SIGKILL skipped supervise cleanup).
if(!existsSync(published)){
 writeFileSync(resultPath,JSON.stringify({ok:false,reason:'ALREADY_GONE',stage:published}));
 process.exit(1);
}
let reclaimError=null;
try{stage.reclaimSync();}catch(e){reclaimError=String(e?.message??e);}
const remains=existsSync(published);
const slotRemains=existsSync(stage.slotPath);
writeFileSync(resultPath,JSON.stringify({
 ok:!reclaimError&&!remains&&!slotRemains,
 stage:published,
 opId:stage.opId,
 reclaimError,
 remains,
 slotRemains
}));
process.exit(reclaimError||remains||slotRemains?1:0);
JS
SCT_F4_STAGE_HOLD="$STAGE_HOLD_PY" SCT_F4_STAGE_RESULT="$STAGE_RESULT" \
  "$NODE_BIN" "$HOST_STATE/bridge_sigkill_reclaim.mjs" || {
  echo 'FAIL: bridge SIGKILL reclaim exited non-zero' >&2
  [[ -f "$STAGE_RESULT" ]] && cat "$STAGE_RESULT" >&2 || true
  exit 1
}
test -f "$STAGE_RESULT"
python3 - "$STAGE_RESULT" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf8"))
if not data.get("ok"):
    print("FAIL: bridge SIGKILL reclaim incomplete:", data, file=sys.stderr)
    sys.exit(1)
stage = data.get("stage") or ""
if not stage.startswith("/var/tmp/sct-f4-stage-"):
    print("FAIL: unexpected stage path", stage, file=sys.stderr)
    sys.exit(1)
PY
STAGE_K="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["stage"])' "$STAGE_RESULT")"
# Residual proof: stage gone, no FD holders, no leftover stage_hold processes for this path.
if [[ -e "$STAGE_K" ]]; then
  echo "FAIL: stage remained after bridge reclaim: $STAGE_K" >&2
  exit 1
fi
mapfile -t HOLDERS < <(holders_of "$STAGE_K" || true)
if [[ ${#HOLDERS[@]} -ne 0 ]]; then
  echo "FAIL: residual stage holders after bridge reclaim: ${HOLDERS[*]}" >&2
  exit 1
fi
if pgrep -af "$STAGE_HOLD_PY" >/dev/null 2>&1; then
  echo 'FAIL: residual stage_hold process after bridge reclaim' >&2
  pgrep -af "$STAGE_HOLD_PY" >&2 || true
  exit 1
fi
if ss -ltnp 2>/dev/null | grep -F "$STAGE_K" >/dev/null; then
  echo 'FAIL: residual listener referencing stage after reclaim' >&2
  exit 1
fi
echo 'PASS: R3.6-F4 Node netns exclusive stage cleanup externally verified' | tee -a "$TMP/out.log"

# ---------------------------------------------------------------------------
# Targeted lifecycle: acquire/ready/publish/reclaim failures + op binding
# ---------------------------------------------------------------------------
LIFECYCLE_RESULT="$HOST_STATE/lifecycle-failures.json"
rm -f -- "$LIFECYCLE_RESULT"
cat > "$HOST_STATE/stage_bind_only.py" <<'PY'
"""Create an op-bound exclusive stage without publishing (interrupt-before-publish)."""
import importlib.util
import sys
spec = importlib.util.spec_from_file_location("iso", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
uid, gid = mod.target_ids()
path = mod.create_exclusive_stage(uid, gid)
print(path)
PY
cat > "$HOST_STATE/stage_bind_incomplete.py" <<'PY'
"""Simulate interrupt during op.id stamp: stage dir exists, op.id absent (only .tmp)."""
import importlib.util
import os
import sys
spec = importlib.util.spec_from_file_location("iso", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
uid, gid = mod.target_ids()
op = mod.stage_op_id()
if not op:
    raise SystemExit("NETNS_STAGE_OP")
path = os.path.join(mod.STAGE_BASE, mod.STAGE_PREFIX + op)
os.mkdir(path)
os.chown(path, 0, gid)
os.chmod(path, 0o710)
relay = os.path.join(path, "relay")
preserve = os.path.join(path, "preserve")
os.makedirs(relay, mode=0o700)
os.makedirs(preserve, mode=0o755)
os.chown(relay, uid, gid)
os.chmod(relay, 0o700)
os.chown(preserve, uid, gid)
os.chmod(preserve, 0o755)
# Partial stamp: write .tmp only — rename never happens (interrupt mid-bind).
tmp = os.path.join(path, "op.id.tmp")
with open(tmp, "w", encoding="ascii") as handle:
    handle.write(op)
    handle.flush()
    os.fsync(handle.fileno())
os.chmod(tmp, 0o600)
os.chown(tmp, uid, gid)
print(path)
PY
cat > "$HOST_STATE/lifecycle_failures.mjs" <<JS
import {spawn,spawnSync} from 'node:child_process';
import {existsSync,readFileSync,writeFileSync} from 'node:fs';
import {createHostPgProxy,createOperationStage,isolatePythonPath} from '${PROXY_MOD_ABS}';
const isolate=isolatePythonPath();
const results={};

function assert(cond,label){if(!cond)throw Error(label);}

// 1) Partial acquisition: stage slot only — reclaim cleans slot, no cross paths.
{
 const stage=createOperationStage();
 assert(existsSync(stage.slotPath),'SLOT_MISSING');
 assert(stage.readPublished()==='','PUBLISH_PREMATURE');
 assert(!existsSync(stage.expectedStage),'STAGE_PREMATURE');
 stage.reclaimSync();
 assert(!existsSync(stage.slotPath),'SLOT_REMAINS');
 assert(!existsSync(stage.expectedStage),'STAGE_REMAINS');
 results.slotOnlyReclaim=true;
}

// 2) Interrupt before publish: bind-before-publish stage exists; publish empty;
//    reclaimSync must remove via expectedStage + --op-id (not publish content).
{
 const stage=createOperationStage();
 const binder=process.env.SCT_F4_STAGE_BIND;
 assert(typeof binder==='string'&&binder.length>0,'BIND_SCRIPT');
 const created=spawnSync('sudo',['-n','SCT_F4_STAGE_OP='+stage.opId,'PATH='+process.env.PATH,'HOME='+(process.env.HOME||'/var/tmp'),
  'python3',binder,isolate],{encoding:'utf8',env:{PATH:process.env.PATH,LC_ALL:'C'}});
 assert(created.status===0,'BIND_CREATE:'+String(created.stderr||created.stdout||''));
 const path=(created.stdout||'').trim();
 assert(path===stage.expectedStage,'BIND_PATH');
 assert(existsSync(path+'/op.id'),'BIND_OP_FILE');
 assert(readFileSync(path+'/op.id','utf8').trim()===stage.opId,'BIND_OP_VALUE');
 assert(stage.readPublished()==='','PUBLISH_STILL_EMPTY');
 stage.reclaimSync();
 assert(!existsSync(path),'INTERRUPT_STAGE_REMAINS');
 assert(!existsSync(stage.slotPath),'INTERRUPT_SLOT_REMAINS');
 results.interruptBeforePublish=true;
}

// 2b) Interrupt during op.id creation: stage at expected path, no complete op.id.
{
 const stage=createOperationStage();
 const incomplete=process.env.SCT_F4_STAGE_BIND_INCOMPLETE;
 assert(typeof incomplete==='string'&&incomplete.length>0,'BIND_INCOMPLETE_SCRIPT');
 const created=spawnSync('sudo',['-n','SCT_F4_STAGE_OP='+stage.opId,'PATH='+process.env.PATH,'HOME='+(process.env.HOME||'/var/tmp'),
  'python3',incomplete,isolate],{encoding:'utf8',env:{PATH:process.env.PATH,LC_ALL:'C'}});
 assert(created.status===0,'INCOMPLETE_CREATE:'+String(created.stderr||created.stdout||''));
 const path=(created.stdout||'').trim();
 assert(path===stage.expectedStage,'INCOMPLETE_PATH');
 assert(!existsSync(path+'/op.id'),'INCOMPLETE_HAS_OP');
 assert(existsSync(path+'/op.id.tmp'),'INCOMPLETE_TMP');
 // Owning op reclaim must succeed; foreign op-id must still fail closed.
 const foreign=createOperationStage();
 const cross=spawnSync('sudo',['-n','python3',isolate,'--cleanup-stage',path,'--op-id',foreign.opId],{encoding:'utf8',env:{PATH:process.env.PATH,LC_ALL:'C'}});
 assert(cross.status!==0,'INCOMPLETE_CROSS_OK');
 assert(existsSync(path),'INCOMPLETE_CROSS_REMOVED');
 foreign.reclaimSync();
 stage.reclaimSync();
 assert(!existsSync(path),'INCOMPLETE_STAGE_REMAINS');
 assert(!existsSync(stage.slotPath),'INCOMPLETE_SLOT_REMAINS');
 results.interruptDuringOpId=true;
}

// 3) Privileged reclaim rejects wrong op-id (no cross-removal); correct reclaim wins.
{
 const hold=process.env.SCT_F4_STAGE_HOLD;
 const a=createOperationStage();
 const b=createOperationStage();
 const childA=spawn('sudo',['-n',...a.sudoAssigns,'SCT_F4_STAGE_TOKEN=LA','PATH='+process.env.PATH,'HOME='+(process.env.HOME||'/var/tmp'),
  'python3',isolate,'--supervise','--','python3',hold],{stdio:['ignore','ignore','ignore'],env:{PATH:process.env.PATH,HOME:process.env.HOME,LC_ALL:'C'}});
 const childB=spawn('sudo',['-n',...b.sudoAssigns,'SCT_F4_STAGE_TOKEN=LB','PATH='+process.env.PATH,'HOME='+(process.env.HOME||'/var/tmp'),
  'python3',isolate,'--supervise','--','python3',hold],{stdio:['ignore','ignore','ignore'],env:{PATH:process.env.PATH,HOME:process.env.HOME,LC_ALL:'C'}});
 // The supervisor publishes before spawning unshare; stage_root publishes
 // again before starting stage_hold. Wait for both holders' token files,
 // not just the first publication, or the second legitimate publish can
 // overwrite the deliberately altered fixture before reclaimSync reads it.
 let pubA='',pubB='',ready=false;
 function holderReady(path,token){
  try{return readFileSync(path+'/preserve/token','utf8')===token;}catch{return false;}
 }
 for(let i=0;i<100;i++){
  pubA=a.readPublished();pubB=b.readPublished();
  if(pubA===a.expectedStage&&pubB===b.expectedStage&&
     holderReady(pubA,'LA')&&holderReady(pubB,'LB')){ready=true;break;}
  await new Promise(r=>setTimeout(r,50));
 }
 assert(pubA===a.expectedStage&&pubB===b.expectedStage,'OP_PUBLISH');
 assert(ready,'OP_HOLDERS_NOT_READY');
 assert(existsSync(pubA)&&existsSync(pubB),'OP_STAGES');
 // Wrong op-id against B's path must fail closed and leave B intact.
 const wrong=spawnSync('sudo',['-n','python3',isolate,'--cleanup-stage',pubB,'--op-id',a.opId],{encoding:'utf8',env:{PATH:process.env.PATH,LC_ALL:'C'}});
 assert(wrong.status!==0,'CROSS_SHOULD_FAIL');
 assert(existsSync(pubB),'CROSS_REMOVED_B');
 assert(existsSync(pubA),'CROSS_REMOVED_A');
 // Forged publish path (A's slot points at B) must be rejected by reclaimSync.
 writeFileSync(a.publishPath,pubB,{encoding:'utf8',mode:0o600});
 assert(a.readPublished()===pubB,'FORGE_FIXTURE_NOT_STABLE');
 let forgedErr=null;
 try{a.reclaimSync();}catch(e){forgedErr=e?.message??String(e);}
 assert(forgedErr==='STAGE_OP_MISMATCH','FORGE_NOT_REJECTED');
 assert(existsSync(pubA)&&existsSync(a.slotPath),'FORGE_REMOVED_A');
 assert(existsSync(pubB),'FORGE_REMOVED_B');
 // Restore correct publish for A's real reclaim; independent of B.
 writeFileSync(a.publishPath,pubA,{encoding:'utf8',mode:0o600});
 try{childA.kill('SIGKILL');}catch{}
 await new Promise(r=>childA.once('close',r));
 a.reclaimSync();
 assert(!existsSync(pubA),'A_REMAINS');
 assert(existsSync(pubB),'B_LOST_AFTER_A');
 try{childB.kill('SIGKILL');}catch{}
 await new Promise(r=>childB.once('close',r));
 b.reclaimSync();
 assert(!existsSync(pubB),'B_REMAINS');
 results.opBindingReject=true;
}

// 4) Readiness failure + independent reclaim/close + concurrency counter recovery.
{
 let active=0;
 async function protectedOp(run){
  active++;
  let proxy,stage,runErr,reclaimErr,closeErr;
  try{
   proxy=createHostPgProxy();
   stage=createOperationStage();
   await run(proxy,stage);
  }catch(e){runErr=e;}
  finally{
   try{stage?.reclaimSync();}catch(e){reclaimErr=e;}
   try{if(proxy)await proxy.close();}catch(e){closeErr=e;}
   active--;
  }
  return {runErr,reclaimErr,closeErr,active,stage,proxy};
 }
 // Ready failure: gate never appears → host-proxy exits before READY; finally still cleans.
 const gate=process.env.SCT_F4_LIFECYCLE_GATE;
 assert(typeof gate==='string'&&gate.length>0,'GATE_PATH');
 process.env.SCT_F4_HOST_PROXY_READY_GATE=gate;
 const readyFail=await protectedOp(async(proxy,stage)=>{
  await proxy.ready();
 });
 delete process.env.SCT_F4_HOST_PROXY_READY_GATE;
 assert(readyFail.runErr,'READY_SHOULD_FAIL');
 assert(!readyFail.reclaimErr,'READY_RECLAIM_ERR');
 assert(!existsSync(readyFail.stage.slotPath),'READY_SLOT_REMAINS');
 assert(readyFail.active===0,'READY_ACTIVE');
 // Reclaim error must not block proxy.close (independent cleanup).
 const indep=await protectedOp(async(proxy,stage)=>{
  await proxy.ready();
  // Forge publish to a foreign op path so reclaim throws STAGE_OP_MISMATCH.
  const peer=createOperationStage();
  writeFileSync(stage.publishPath,peer.expectedStage,{encoding:'utf8',mode:0o600});
  peer.reclaimSync();
  throw Error('FORCED_RUN');
 });
 assert(indep.runErr?.message==='FORCED_RUN','INDEP_RUN');
 assert(indep.reclaimErr?.message==='STAGE_OP_MISMATCH','INDEP_RECLAIM');
 assert(!indep.closeErr,'INDEP_CLOSE_BLOCKED');
 assert(indep.active===0,'INDEP_ACTIVE');
 assert(!existsSync(indep.proxy.dirPath),'INDEP_PROXY_DIR');
 // Fail-closed reclaim left the slot; sweep only this proof's residue.
 spawnSync('rm',['-rf','--',indep.stage.slotPath],{encoding:'utf8'});
 assert(!existsSync(indep.stage.slotPath),'INDEP_SLOT_SWEEP');
 results.readyAndIndependentCleanup=true;
}

// 5) Idempotent reclaim after clean supervise exit (stage already removed by finally).
{
 const stage=createOperationStage();
 const finished=spawnSync('sudo',['-n',...stage.sudoAssigns,'PATH='+process.env.PATH,'HOME='+(process.env.HOME||'/var/tmp'),
  'python3',isolate,'--supervise','--','/bin/true'],{encoding:'utf8',env:{PATH:process.env.PATH,HOME:process.env.HOME,LC_ALL:'C'}});
 assert(finished.status===0,'CLEAN_SUPERVISE');
 assert(stage.readPublished()===stage.expectedStage,'CLEAN_PUBLISH');
 assert(!existsSync(stage.expectedStage),'CLEAN_STAGE_GONE');
 stage.reclaimSync();
 assert(!existsSync(stage.slotPath),'CLEAN_SLOT_REMAINS');
 results.idempotentReclaim=true;
}

writeFileSync(process.env.SCT_F4_LIFECYCLE_RESULT,JSON.stringify({ok:true,...results}));
process.exit(0);
JS
LIFECYCLE_GATE="$HOST_STATE/host-proxy.ready.gate"
rm -f -- "$LIFECYCLE_GATE"
SCT_F4_STAGE_HOLD="$STAGE_HOLD_PY" SCT_F4_LIFECYCLE_RESULT="$LIFECYCLE_RESULT" \
SCT_F4_LIFECYCLE_GATE="$LIFECYCLE_GATE" SCT_F4_STAGE_BIND="$HOST_STATE/stage_bind_only.py" \
SCT_F4_STAGE_BIND_INCOMPLETE="$HOST_STATE/stage_bind_incomplete.py" \
  "$NODE_BIN" "$HOST_STATE/lifecycle_failures.mjs" || {
  echo 'FAIL: lifecycle failure proofs exited non-zero' >&2
  [[ -f "$LIFECYCLE_RESULT" ]] && cat "$LIFECYCLE_RESULT" >&2 || true
  exit 1
}
test -f "$LIFECYCLE_RESULT"
python3 - "$LIFECYCLE_RESULT" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf8"))
need = ("slotOnlyReclaim", "interruptBeforePublish", "interruptDuringOpId", "opBindingReject", "readyAndIndependentCleanup", "idempotentReclaim")
if not data.get("ok") or any(not data.get(k) for k in need):
    print("FAIL: lifecycle failure proofs incomplete:", data, file=sys.stderr)
    sys.exit(1)
PY
echo 'PASS: R3.6-F4 Node netns lifecycle failure proofs (acquire/ready/publish/reclaim)' | tee -a "$TMP/out.log"

# Stop decoy listeners (success path only reaches here).
kill -KILL "$SIBLING_PID" 2>/dev/null || true
wait "$SIBLING_PID" 2>/dev/null || true
SIBLING_PID=""
kill -KILL "$DECOY_PID" 2>/dev/null || true
wait "$DECOY_PID" 2>/dev/null || true
DECOY_PID=""
sudo -n kill -KILL "$RUN_DECOY_PID" 2>/dev/null || true
wait "$RUN_DECOY_PID" 2>/dev/null || true
RUN_DECOY_PID=""
kill -KILL "$ABSTRACT_PID" 2>/dev/null || true
wait "$ABSTRACT_PID" 2>/dev/null || true
ABSTRACT_PID=""
rm -f -- "$DECOY" "$PRESERVE_SIBLING_SOCK"
sudo -n rm -rf -- /run/sct-f4-audit

echo 'PASS: R3.6-F4 Node effective network isolation self-test (disposable netns; no PostgreSQL)'
echo 'PASS: R3.6-F4 Node netns hardening gates complete'
