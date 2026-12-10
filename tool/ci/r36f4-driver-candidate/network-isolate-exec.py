#!/usr/bin/env python3
# Disposable netns+mount+pid bootstrap for R3.6-F4 Node transport children.
# Privileged setup then harden the child via setpriv (uid/gid, caps, nnp, PDEATHSIG).
# Hides host Unix sockets under /tmp, /run and /var/run; exposes only the private relay.
# Subreaper + PID namespace so reparented descendants stay supervised and are reaped.
import ctypes
import fcntl
import os
import re
import shutil
import signal
import select
import socket
import stat
import struct
import subprocess
import sys
import tempfile
import threading
import time

STAGE_OP_RE = re.compile(r"^[0-9a-f]{16}$")

IFF_UP = 0x1
SIOCGIFFLAGS = 0x8913
SIOCSIFFLAGS = 0x8914
PG_HOST = "127.0.0.1"
PG_PORT = 54322
RELAY_MOUNT = "/run/sct-f4-relay"
PRESERVE_MOUNT = "/run/sct-f4-preserve"
STAGE_BASE = "/var/tmp"
STAGE_PREFIX = "sct-f4-stage-"
PR_SET_CHILD_SUBREAPER = 36
PR_SET_NO_NEW_PRIVS = 38

# Isolation limit (pathname Unix): only /tmp, /run and /var/run are covered with
# empty tmpfs. Paths under /var/tmp, $HOME, the repo, etc. remain shared with the
# host. Preserve staging copies regular files/dirs from covered trees only and
# never reifies sockets or live symlinks to locations outside those trees.
# Stage/op slots under /var/tmp are intentionally host-visible for bridge reclaim
# after SIGKILL; this is disposable CI isolation, not absolute production isolation.


def libc_prctl():
    libc = ctypes.CDLL(None, use_errno=True)
    libc.prctl.argtypes = [ctypes.c_int, ctypes.c_ulong, ctypes.c_ulong, ctypes.c_ulong, ctypes.c_ulong]
    libc.prctl.restype = ctypes.c_int
    return libc


def set_child_subreaper():
    libc = libc_prctl()
    if libc.prctl(PR_SET_CHILD_SUBREAPER, 1, 0, 0, 0) != 0:
        raise SystemExit("NETNS_SUBREAPER")


def bring_up_loopback():
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        name = b"lo"
        request = struct.pack("16sH14s", name, 0, b"\0" * 14)
        flags = struct.unpack("16sH14s", fcntl.ioctl(sock, SIOCGIFFLAGS, request))[1]
        request = struct.pack("16sH14s", name, flags | IFF_UP, b"\0" * 14)
        fcntl.ioctl(sock, SIOCSIFFLAGS, request)
    finally:
        sock.close()


def assert_no_default_route():
    with open("/proc/net/route", "r", encoding="ascii") as handle:
        lines = handle.read().splitlines()
    for line in lines[1:]:
        parts = line.split()
        if len(parts) >= 2 and parts[1] == "00000000":
            raise SystemExit("NETNS_DEFAULT_ROUTE")
    try:
        with open("/proc/net/ipv6_route", "r", encoding="ascii") as handle:
            for line in handle:
                parts = line.split()
                if len(parts) >= 5 and parts[0] == "00000000000000000000000000000000" and parts[1] == "00":
                    if parts[4] != "00000000000000000000000000000000":
                        raise SystemExit("NETNS_DEFAULT_ROUTE6")
    except FileNotFoundError:
        pass


def target_ids():
    if os.geteuid() != 0:
        return os.getuid(), os.getgid()
    try:
        uid = int(os.environ["SUDO_UID"])
        gid = int(os.environ["SUDO_GID"])
    except (KeyError, ValueError) as exc:
        raise SystemExit("NETNS_SUDO_IDENTITY") from exc
    if uid == 0 or gid == 0:
        raise SystemExit("NETNS_SUDO_IDENTITY")
    return uid, gid


def verify_private_sock(sock_path, uid):
    if not sock_path or len(sock_path) > 200 or "\0" in sock_path:
        raise SystemExit("NETNS_PROXY_PATH")
    if not os.path.exists(sock_path):
        raise SystemExit("NETNS_PROXY_MISSING")
    sock_st = os.lstat(sock_path)
    if not stat.S_ISSOCK(sock_st.st_mode):
        raise SystemExit("NETNS_PROXY_NOT_SOCK")
    if sock_st.st_uid != uid:
        raise SystemExit("NETNS_PROXY_OWNER")
    if stat.S_IMODE(sock_st.st_mode) != 0o600:
        raise SystemExit("NETNS_PROXY_MODE")
    parent = os.path.dirname(sock_path)
    dir_st = os.lstat(parent)
    if not stat.S_ISDIR(dir_st.st_mode):
        raise SystemExit("NETNS_PROXY_DIR")
    if dir_st.st_uid != uid:
        raise SystemExit("NETNS_PROXY_DIR_OWNER")
    if stat.S_IMODE(dir_st.st_mode) != 0o700:
        raise SystemExit("NETNS_PROXY_DIR_MODE")
    return os.path.realpath(parent), os.path.basename(sock_path)


def stage_base_ok(path):
    if not path or len(path) > 512 or "\0" in path or ".." in path.split("/"):
        return False
    if not path.startswith(STAGE_BASE + "/" + STAGE_PREFIX):
        return False
    try:
        real = os.path.realpath(path)
    except OSError:
        return False
    return real == path and real.startswith(STAGE_BASE + "/" + STAGE_PREFIX)


def publish_stage_path(path):
    """Atomically publish the host-visible stage path for external supervisors."""
    dest = os.environ.get("SCT_F4_STAGE_PUBLISH", "")
    if not dest:
        return
    if len(dest) > 512 or "\0" in dest:
        raise SystemExit("NETNS_STAGE_PUBLISH")
    parent = os.path.dirname(dest)
    if parent and not os.path.isdir(parent):
        raise SystemExit("NETNS_STAGE_PUBLISH")
    tmp = dest + ".tmp"
    with open(tmp, "w", encoding="ascii") as handle:
        handle.write(path)
        handle.flush()
        os.fsync(handle.fileno())
    os.chmod(tmp, 0o600)
    # Own as the invoking (non-root) identity so the external supervisor can read it.
    if os.geteuid() == 0:
        uid, gid = target_ids()
        os.chown(tmp, uid, gid)
    os.rename(tmp, dest)


def stage_op_id():
    """Optional bridge/harness operation id (16 hex) binding stage ↔ publish slot."""
    op = os.environ.get("SCT_F4_STAGE_OP", "")
    if not op:
        return ""
    if not STAGE_OP_RE.fullmatch(op):
        raise SystemExit("NETNS_STAGE_OP")
    return op


def write_stage_op_binding(stage, op_id):
    """Stamp exclusive stage with the operation id before publish (bind-before-publish).

    Owned by the invoking (non-root) identity so the external supervisor can verify
    the binding without a privileged read; cleanup still re-checks as root.
    """
    if not STAGE_OP_RE.fullmatch(op_id):
        raise SystemExit("NETNS_STAGE_OP")
    if not stage_base_ok(stage):
        raise SystemExit("NETNS_STAGE_PATH")
    dest = os.path.join(stage, "op.id")
    tmp = dest + ".tmp"
    with open(tmp, "w", encoding="ascii") as handle:
        handle.write(op_id)
        handle.flush()
        os.fsync(handle.fileno())
    os.chmod(tmp, 0o600)
    if os.geteuid() == 0:
        uid, gid = target_ids()
        os.chown(tmp, uid, gid)
    os.rename(tmp, dest)


def verify_stage_op_binding(stage, op_id):
    """Fail-closed reclaim identity for this operation's expected stage path.

    - Path must equal /var/tmp/sct-f4-stage-{op_id} (no cross-op removal).
    - Complete op.id must match op_id.
    - Missing or empty op.id (interrupted bind-before-publish) still allows reclaim
      of THIS expected path only — never a foreign path or a mismatched stamp.
    """
    if not STAGE_OP_RE.fullmatch(op_id):
        raise SystemExit("NETNS_STAGE_OP")
    expected = os.path.join(STAGE_BASE, STAGE_PREFIX + op_id)
    if stage != expected or not stage_base_ok(stage):
        raise SystemExit("NETNS_STAGE_OP_MISMATCH")
    binding = os.path.join(stage, "op.id")
    try:
        st = os.lstat(binding)
    except FileNotFoundError:
        # Interrupt during write_stage_op_binding before rename: path is still ours.
        return
    if stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode):
        raise SystemExit("NETNS_STAGE_OP_MISMATCH")
    with open(binding, "r", encoding="ascii") as handle:
        got = handle.read().strip()
    if not got:
        # Empty stamp after partial write — reclaim this expected path only.
        return
    if got != op_id:
        raise SystemExit("NETNS_STAGE_OP_MISMATCH")


def create_exclusive_stage(uid, gid):
    """Atomically create a per-operation stage dir (not keyed by namespaced PID)."""
    if not os.path.isdir(STAGE_BASE):
        raise SystemExit("NETNS_STAGE_BASE")
    op = stage_op_id()
    if op:
        # Deterministic path from operation id so reclaim works even if publish is interrupted.
        path = os.path.join(STAGE_BASE, STAGE_PREFIX + op)
        try:
            os.mkdir(path)
        except FileExistsError as exc:
            raise SystemExit("NETNS_STAGE_CREATE") from exc
    else:
        # mkdtemp is O_EXCL-atomic; name includes random entropy, never os.getpid().
        path = tempfile.mkdtemp(prefix=STAGE_PREFIX, dir=STAGE_BASE)
    try:
        # Root-owned stage root with group=target and 0710: only root lists/deletes,
        # but the operation identity can traverse into relay/preserve for stamps and
        # external supervisor verification without world-executable stage roots.
        os.chown(path, 0, gid)
        os.chmod(path, 0o710)
        relay = os.path.join(path, "relay")
        preserve = os.path.join(path, "preserve")
        os.makedirs(relay, mode=0o700, exist_ok=False)
        os.makedirs(preserve, mode=0o755, exist_ok=False)
        os.chown(relay, uid, gid)
        os.chmod(relay, 0o700)
        os.chown(preserve, uid, gid)
        os.chmod(preserve, 0o755)
        if op:
            write_stage_op_binding(path, op)
    except (OSError, SystemExit) as exc:
        # Any failure after mkdir (incl. interrupted/failed op.id stamp) must not leak.
        try:
            shutil.rmtree(path)
        except OSError:
            pass
        if isinstance(exc, SystemExit):
            raise
        raise SystemExit("NETNS_STAGE_CREATE") from exc
    if not stage_base_ok(path):
        try:
            shutil.rmtree(path)
        except OSError:
            pass
        raise SystemExit("NETNS_STAGE_PATH")
    return path


def adopt_stage(path, uid, gid):
    """Use a stage directory prepared by the host supervisor (SCT_F4_STAGE_DIR)."""
    if not stage_base_ok(path):
        raise SystemExit("NETNS_STAGE_PATH")
    st = os.lstat(path)
    if not stat.S_ISDIR(st.st_mode) or stat.S_ISLNK(st.st_mode):
        raise SystemExit("NETNS_STAGE_PATH")
    if st.st_uid != 0 or st.st_gid != gid or stat.S_IMODE(st.st_mode) != 0o710:
        raise SystemExit("NETNS_STAGE_OWNER")
    relay = os.path.join(path, "relay")
    preserve = os.path.join(path, "preserve")
    if not os.path.isdir(relay):
        os.makedirs(relay, mode=0o700, exist_ok=False)
    if not os.path.isdir(preserve):
        os.makedirs(preserve, mode=0o755, exist_ok=False)
    os.chown(relay, uid, gid)
    os.chmod(relay, 0o700)
    os.chown(preserve, uid, gid)
    os.chmod(preserve, 0o755)
    return path


def stage_root(uid, gid):
    prepared = os.environ.get("SCT_F4_STAGE_DIR", "")
    if prepared:
        path = adopt_stage(prepared, uid, gid)
    else:
        path = create_exclusive_stage(uid, gid)
    publish_stage_path(path)
    return path


def stage_fd_holders(stage):
    """Host-visible PIDs that hold an open FD under this exclusive stage path."""
    if not stage_base_ok(stage):
        return []
    holders = set()
    prefix = stage.rstrip("/") + "/"
    for entry in os.listdir("/proc"):
        if not entry.isdigit():
            continue
        pid = int(entry)
        fd_dir = f"/proc/{pid}/fd"
        try:
            names = os.listdir(fd_dir)
        except OSError:
            continue
        for name in names:
            try:
                target = os.readlink(os.path.join(fd_dir, name))
            except OSError:
                continue
            if target == stage or target.startswith(prefix):
                holders.add(pid)
                break
    return sorted(holders)


def stage_env_holders(stage):
    """PIDs whose environ binds SCT_F4_STAGE_DIR to this exclusive stage (this op only)."""
    if not stage_base_ok(stage):
        return []
    needle = f"SCT_F4_STAGE_DIR={stage}".encode("ascii")
    holders = set()
    for entry in os.listdir("/proc"):
        if not entry.isdigit():
            continue
        pid = int(entry)
        try:
            raw = open(f"/proc/{pid}/environ", "rb").read()
        except OSError:
            continue
        if needle in raw.split(b"\0"):
            holders.add(pid)
    return sorted(holders)


def stage_operation_holders(stage):
    """Union of FD holders and env-bound processes for this stage path only."""
    return sorted(set(stage_fd_holders(stage)) | set(stage_env_holders(stage)))


def remove_stage_verified(stage):
    """Remove the stage directory and refuse success if it still exists."""
    if not stage_base_ok(stage):
        raise SystemExit("NETNS_STAGE_PATH")
    if os.path.lexists(stage):
        try:
            shutil.rmtree(stage)
        except OSError as exc:
            raise SystemExit("NETNS_STAGE_CLEANUP") from exc
    if os.path.lexists(stage):
        raise SystemExit("NETNS_STAGE_CLEANUP")


def cleanup_stage_external(stage, op_id=""):
    """External supervisor reclaim: kill only holders of THIS stage, then remove it.

    Restricted to stage_base_ok paths — never sweeps unrelated /var/tmp trees.
    When op_id is provided, refuse unless path and stage/op.id bind to that operation
    (prevents cross-removal via a forged publish path).
    Idempotent when the stage is already gone (supervise finally may have removed it).
    Fail-closed: any leftover path or holder is NETNS_STAGE_CLEANUP.
    """
    if not stage_base_ok(stage):
        raise SystemExit("NETNS_STAGE_PATH")
    if not os.path.lexists(stage):
        return
    if op_id:
        verify_stage_op_binding(stage, op_id)
    # Reap processes still attached to this operation's stage (SIGKILL of sudo can
    # leave the unshare tree alive without running supervise finally). Match by
    # open FDs under the stage and by SCT_F4_STAGE_DIR environ binding.
    for _ in range(12):
        holders = stage_operation_holders(stage)
        if not holders:
            break
        for pid in holders:
            try:
                os.kill(pid, signal.SIGKILL)
            except (ProcessLookupError, PermissionError):
                pass
            try:
                os.killpg(pid, signal.SIGKILL)
            except (ProcessLookupError, PermissionError, OSError):
                pass
        time.sleep(0.05)
    holders = stage_operation_holders(stage)
    if holders:
        raise SystemExit("NETNS_STAGE_CLEANUP")
    remove_stage_verified(stage)
    if stage_operation_holders(stage):
        raise SystemExit("NETNS_STAGE_CLEANUP")


def copy_preserve(paths, stage):
    """Copy path trees into stage/preserve so covering /tmp cannot disconnect them."""
    mapping = {}
    index = 0
    for path in paths:
        if not path or not os.path.exists(path):
            continue
        # Refuse to stage through a symlink at the path root — resolve only for coverage test.
        try:
            root_st = os.lstat(path)
        except FileNotFoundError:
            continue
        if stat.S_ISLNK(root_st.st_mode):
            # Symlink roots are not re-materialized; only their covered regular targets may stage.
            try:
                real = os.path.realpath(path)
                root_st = os.lstat(real)
            except FileNotFoundError:
                continue
            if stat.S_ISLNK(root_st.st_mode):
                continue
        else:
            real = os.path.realpath(path)
        # Only stage paths that would disappear under /tmp, /run or /var/run covers.
        if not (real.startswith("/tmp/") or real.startswith("/run/") or real.startswith("/var/run/")):
            continue
        # Never stage the authorized relay mount points themselves here.
        if real == RELAY_MOUNT or real.startswith(RELAY_MOUNT + "/") or real == PRESERVE_MOUNT or real.startswith(
            PRESERVE_MOUNT + "/"
        ):
            continue
        try:
            st = os.lstat(real)
        except FileNotFoundError:
            continue
        # Never stage sockets/devices/symlinks — host Unix listeners must stay unreachable.
        if not (stat.S_ISDIR(st.st_mode) or stat.S_ISREG(st.st_mode)):
            continue
        key = real
        if key in mapping:
            continue
        dest = os.path.join(stage, "preserve", f"p{index}")
        index += 1
        if stat.S_ISDIR(st.st_mode):
            # Skip sockets, devices and symlinks so preserve mounts cannot re-expose
            # host listeners via live links to paths outside the covered mounts.
            def _ignore_special(_dir, names):
                ignored = []
                for name in names:
                    try:
                        mode = os.lstat(os.path.join(_dir, name)).st_mode
                    except FileNotFoundError:
                        continue
                    if stat.S_ISLNK(mode) or not (stat.S_ISDIR(mode) or stat.S_ISREG(mode)):
                        ignored.append(name)
                return ignored

            shutil.copytree(real, dest, symlinks=False, dirs_exist_ok=False, ignore=_ignore_special)
        else:
            os.makedirs(os.path.dirname(dest), exist_ok=True)
            shutil.copy2(real, dest)
        mapping[key] = dest
    return mapping


def rewrite_path(path, mapping):
    if not path:
        return path
    try:
        real = os.path.realpath(path)
    except FileNotFoundError:
        real = path
    # Longest-prefix match against staged sources.
    best = None
    for source, dest in mapping.items():
        if real == source or real.startswith(source.rstrip("/") + "/"):
            if best is None or len(source) > len(best[0]):
                best = (source, dest)
    if best is None:
        return path
    source, dest = best
    return dest + real[len(source) :]


def chown_tree(path, uid, gid):
    """Ensure staged preserve/relay trees are readable after setpriv uid drop."""
    for root, dirs, files in os.walk(path, followlinks=False):
        try:
            os.chown(root, uid, gid)
            os.chmod(root, 0o755)
        except OSError as exc:
            raise SystemExit("NETNS_PRESERVE_CHOWN") from exc
        for name in dirs + files:
            target = os.path.join(root, name)
            try:
                st = os.lstat(target)
                if stat.S_ISLNK(st.st_mode):
                    continue
                os.chown(target, uid, gid)
                mode = stat.S_IMODE(st.st_mode)
                # Always grant owner read(+exec for dirs/executables); keep write bits.
                if stat.S_ISDIR(st.st_mode):
                    os.chmod(target, 0o755)
                else:
                    os.chmod(target, mode | 0o400 | (0o100 if mode & 0o100 else 0))
            except OSError as exc:
                raise SystemExit("NETNS_PRESERVE_CHOWN") from exc


def hide_host_socket_dirs(uid, gid, stage_relay, stage_preserve):
    """Replace /tmp, /run and /var/run views so host Unix sockets are unreachable."""
    subprocess.check_call(["mount", "--make-rprivate", "/"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    subprocess.check_call(
        ["mount", "-t", "tmpfs", "-o", f"mode=0700,uid={uid},gid={gid},size=2M", "sct-f4-tmp", "/tmp"],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    if os.listdir("/tmp"):
        raise SystemExit("NETNS_TMP_NOT_EMPTY")

    # Cover /run after staging; re-bind only SCT mounts.
    subprocess.check_call(
        ["mount", "-t", "tmpfs", "-o", "mode=0755,size=4M", "sct-f4-run", "/run"],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    os.makedirs(RELAY_MOUNT, mode=0o700, exist_ok=True)
    os.makedirs(PRESERVE_MOUNT, mode=0o755, exist_ok=True)
    subprocess.check_call(["mount", "--bind", stage_relay, RELAY_MOUNT], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    subprocess.check_call(
        ["mount", "--bind", stage_preserve, PRESERVE_MOUNT], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL
    )

    # /var/run is usually a symlink to /run (already covered). If it is a distinct dir, hide it too.
    if not os.path.islink("/var/run") and os.path.isdir("/var/run"):
        subprocess.check_call(
            ["mount", "-t", "tmpfs", "-o", "mode=0755,size=1M", "sct-f4-varrun", "/var/run"],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )


def splice(a, b):
    try:
        while True:
            readable, _, _ = select.select([a, b], [], [], 30.0)
            if not readable:
                break
            for src in readable:
                dst = b if src is a else a
                data = src.recv(65536)
                if not data:
                    return
                dst.sendall(data)
    except OSError:
        return
    finally:
        for sock in (a, b):
            try:
                sock.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            try:
                sock.close()
            except OSError:
                pass


def run_host_proxy(sock_path):
    if not sock_path or len(sock_path) > 200 or "\0" in sock_path:
        raise SystemExit("HOST_PROXY_PATH")
    parent = os.path.dirname(sock_path)
    if not parent or not os.path.isdir(parent):
        raise SystemExit("HOST_PROXY_DIR")
    try:
        os.unlink(sock_path)
    except FileNotFoundError:
        pass
    server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    server.bind(sock_path)
    os.chmod(sock_path, 0o600)
    server.listen(64)
    # Optional disposable CI gate: delay READY until the path appears (readiness-failure proofs).
    gate = os.environ.get("SCT_F4_HOST_PROXY_READY_GATE", "")
    if gate:
        deadline = time.time() + 2.0
        while not os.path.exists(gate):
            if time.time() >= deadline:
                raise SystemExit("HOST_PROXY_GATE")
            time.sleep(0.01)
    sys.stdout.write("READY\n")
    sys.stdout.flush()
    try:
        while True:
            inbound, _ = server.accept()
            try:
                outbound = socket.create_connection((PG_HOST, PG_PORT), timeout=2)
            except OSError:
                inbound.close()
                continue
            threading.Thread(target=splice, args=(inbound, outbound), daemon=True).start()
    finally:
        server.close()
        try:
            os.unlink(sock_path)
        except FileNotFoundError:
            pass


def start_netns_pg_relay(sock_path):
    if not sock_path or not os.path.exists(sock_path):
        raise SystemExit("NETNS_PROXY_MISSING")
    server = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    server.bind((PG_HOST, PG_PORT))
    server.listen(64)
    server.settimeout(0.2)
    stop = threading.Event()

    def accept_loop():
        while not stop.is_set():
            try:
                inbound, _ = server.accept()
            except socket.timeout:
                continue
            except OSError:
                break
            try:
                outbound = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                outbound.settimeout(2)
                outbound.connect(sock_path)
            except OSError:
                inbound.close()
                continue
            threading.Thread(target=splice, args=(inbound, outbound), daemon=True).start()

    thread = threading.Thread(target=accept_loop, daemon=True)
    thread.start()
    return server, stop


def hardened_command(uid, gid, command):
    return [
        "setpriv",
        "--nnp",
        "--inh-caps=-all",
        "--ambient-caps=-all",
        "--bounding-set=-all",
        f"--reuid={uid}",
        f"--regid={gid}",
        "--clear-groups",
        "--pdeathsig=SIGKILL",
        "--",
        *command,
    ]


def proc_children_map():
    kids = {}
    for name in os.listdir("/proc"):
        if not name.isdigit():
            continue
        pid = int(name)
        try:
            with open(f"/proc/{pid}/stat", "r", encoding="ascii") as handle:
                body = handle.read()
            close = body.rfind(")")
            fields = body[close + 2 :].split()
            ppid = int(fields[1])
            kids.setdefault(ppid, []).append(pid)
        except (FileNotFoundError, ProcessLookupError, IndexError, ValueError, PermissionError):
            continue
    return kids


def list_descendants(root_pid):
    kids = proc_children_map()
    found = []
    stack = [root_pid]
    seen = set()
    while stack:
        current = stack.pop()
        for child in kids.get(current, []):
            if child in seen:
                continue
            seen.add(child)
            found.append(child)
            stack.append(child)
    return found


def reap_zombies():
    while True:
        try:
            pid, _ = os.waitpid(-1, os.WNOHANG)
        except ChildProcessError:
            break
        if pid == 0:
            break


class ChildSupervisor:
    def __init__(self, command, env):
        self.command = command
        self.env = env
        self.proc = None
        self._lock = threading.Lock()

    def start(self):
        self.proc = subprocess.Popen(
            self.command,
            env=self.env,
            start_new_session=True,
            close_fds=True,
        )
        return self.proc

    def kill_tree(self, sig=signal.SIGKILL):
        with self._lock:
            proc = self.proc
        if proc is None:
            return
        root = proc.pid
        descendants = list_descendants(root)
        # Also include any process reparented to us (PID 1 / subreaper).
        reparented = [p for p in proc_children_map().get(os.getpid(), []) if p != root]
        try:
            os.killpg(root, sig)
        except (ProcessLookupError, PermissionError):
            pass
        for pid in descendants + reparented:
            try:
                os.kill(pid, sig)
            except (ProcessLookupError, PermissionError):
                pass
        try:
            proc.kill()
        except OSError:
            pass
        reap_zombies()

    def wait(self, timeout=None):
        assert self.proc is not None
        try:
            return self.proc.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            self.kill_tree(signal.SIGKILL)
            try:
                self.proc.wait(timeout=2)
            except subprocess.TimeoutExpired:
                self.kill_tree(signal.SIGKILL)
                self.proc.wait(timeout=2)
            raise

    def residual_descendants(self):
        reap_zombies()
        found = []
        if self.proc is not None:
            found.extend(list_descendants(self.proc.pid))
        # Subreaper / PID1 children other than the direct worker.
        for pid in proc_children_map().get(os.getpid(), []):
            if self.proc is None or pid != self.proc.pid:
                found.append(pid)
        return sorted(set(found))


def port_closed(host, port, attempts=40, delay=0.025):
    for _ in range(attempts):
        probe = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        probe.settimeout(0.1)
        try:
            if probe.connect_ex((host, port)) != 0:
                return True
        finally:
            probe.close()
        time.sleep(delay)
    return False


def stop_relay(server, stop_event):
    if stop_event is not None:
        stop_event.set()
    if server is None:
        return
    try:
        server.shutdown(socket.SHUT_RDWR)
    except OSError:
        pass
    try:
        server.close()
    except OSError:
        pass
    # Refuse to proceed while the netns relay still accepts connections.
    if not port_closed(PG_HOST, PG_PORT):
        raise SystemExit("NETNS_LISTENER_RESIDUAL")


def assert_no_residuals(supervisor, expect_relay_closed):
    residual = supervisor.residual_descendants() if supervisor is not None else []
    if residual:
        raise SystemExit("NETNS_ORPHAN_RESIDUAL")
    if expect_relay_closed and not port_closed(PG_HOST, PG_PORT, attempts=8, delay=0.025):
        raise SystemExit("NETNS_LISTENER_RESIDUAL")


def run_supervise(script_path, forward_argv):
    """Host-side supervisor under sudo: create namespaces via unshare, reap on SIGTERM.

    util-linux `unshare -p --fork` blocks SIGTERM/SIGINT while waiting, so a direct
    `sudo unshare ...` child ignores bridge cancel. This supervisor stays signalable
    and SIGKILLs the unshare tree (PID ns teardown reaps descendants).

    The exclusive stage directory is allocated here on the host (atomic mkdtemp) so
    its identity does not depend on a PID-namespace-local getpid(), and so cancel /
    failure / SIGKILL paths can still verify cleanup from outside the netns.
    """
    if os.geteuid() != 0:
        raise SystemExit("NETNS_ROOT_REQUIRED")
    if "--" not in forward_argv:
        raise SystemExit("NETNS_ARGS")
    uid, gid = target_ids()
    # Bind-before-publish: create_exclusive_stage stamps op.id when SCT_F4_STAGE_OP is set.
    stage = create_exclusive_stage(uid, gid)
    publish_stage_path(stage)
    env = os.environ.copy()
    env["SCT_F4_STAGE_DIR"] = stage
    inner = [sys.executable, script_path, *forward_argv]
    cmd = [
        "unshare",
        "-n",
        "-m",
        "-p",
        "--fork",
        "--mount-proc",
        "--kill-child=SIGKILL",
        "--",
        *inner,
    ]
    proc = subprocess.Popen(cmd, start_new_session=True, env=env)
    shutting_down = {"done": False}
    failure = None

    def boom(_signum=None, _frame=None):
        if shutting_down["done"]:
            return
        shutting_down["done"] = True
        try:
            os.kill(proc.pid, signal.SIGKILL)
        except (ProcessLookupError, PermissionError):
            pass
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except (ProcessLookupError, PermissionError, OSError):
            pass

    signal.signal(signal.SIGTERM, boom)
    signal.signal(signal.SIGINT, boom)
    signal.signal(signal.SIGHUP, boom)
    try:
        return proc.wait()
    finally:
        boom()
        try:
            proc.wait(timeout=2)
        except subprocess.TimeoutExpired:
            boom()
            try:
                proc.wait(timeout=2)
            except subprocess.TimeoutExpired:
                failure = SystemExit("NETNS_SUPERVISE_TIMEOUT")
        try:
            remove_stage_verified(stage)
        except SystemExit as exc:
            failure = exc
        if failure is not None:
            raise failure


def main(argv):
    if len(argv) >= 3 and argv[1] == "--host-proxy":
        run_host_proxy(argv[2])
        return 0
    if len(argv) >= 3 and argv[1] == "--cleanup-stage":
        # Bridge/harness external reclaim after cancel or SIGKILL of sudo/supervise.
        # Optional --op-id binds cleanup to the operation that owns the stage.
        op_id = ""
        if len(argv) >= 5 and argv[3] == "--op-id":
            op_id = argv[4]
        elif len(argv) > 3:
            raise SystemExit("NETNS_ARGS")
        cleanup_stage_external(argv[2], op_id=op_id)
        return 0
    if len(argv) >= 2 and argv[1] == "--supervise":
        return run_supervise(os.path.realpath(argv[0]), argv[2:])
    if "--" not in argv:
        sys.stderr.write(
            "usage: network-isolate-exec.py [--pg-proxy-sock SOCK] -- command...\n"
            "       network-isolate-exec.py --supervise [--pg-proxy-sock SOCK] -- command...\n"
            "       network-isolate-exec.py --host-proxy SOCK\n"
            "       network-isolate-exec.py --cleanup-stage STAGE_DIR [--op-id OP]\n"
        )
        return 2
    index = argv.index("--")
    prefix = argv[1:index]
    command = argv[index + 1 :]
    if not command:
        return 2
    sock_path = ""
    if len(prefix) == 2 and prefix[0] == "--pg-proxy-sock":
        sock_path = prefix[1]
    elif prefix:
        raise SystemExit("NETNS_ARGS")

    if os.geteuid() != 0:
        raise SystemExit("NETNS_ROOT_REQUIRED")
    set_child_subreaper()

    pid_file = os.environ.get("SCT_F4_ISOLATE_PIDFILE", "")
    if pid_file:
        if len(pid_file) > 512 or "\0" in pid_file:
            raise SystemExit("NETNS_PIDFILE")
        # Write after forks from unshare -p so the recorded pid is the supervisor.
        with open(pid_file, "w", encoding="ascii") as handle:
            handle.write(str(os.getpid()))
            handle.flush()
            os.fsync(handle.fileno())

    uid, gid = target_ids()
    bring_up_loopback()
    assert_no_default_route()

    stage = stage_root(uid, gid)
    preserve_paths = list(command)
    for key in (
        "SCT_F4_NODE24_BIN",
        "SCT_F4_ORPHAN_MARKER",
        "SCT_F4_DECOY_SOCK",
        "SCT_F4_SIBLING_SOCK",
        "SCT_F4_ABSTRACT_NAME",
    ):
        if key in os.environ:
            preserve_paths.append(os.environ[key])
    if sock_path:
        preserve_paths.append(sock_path)

    mapping = copy_preserve(preserve_paths, stage)
    chown_tree(os.path.join(stage, "preserve"), uid, gid)
    sock_name = ""
    if sock_path:
        sock_dir, sock_name = verify_private_sock(sock_path, uid)
        # Bind the live socket directory into the stage (sockets cannot be copied).
        subprocess.check_call(
            ["mount", "--bind", sock_dir, os.path.join(stage, "relay")],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
    else:
        # Empty relay dir still needs to be reachable by the dropped uid for probes.
        os.chown(os.path.join(stage, "relay"), uid, gid)
        os.chmod(os.path.join(stage, "relay"), 0o700)

    hide_host_socket_dirs(uid, gid, os.path.join(stage, "relay"), os.path.join(stage, "preserve"))
    # Mount points themselves must be owned by the target identity.
    os.chown(RELAY_MOUNT, uid, gid)
    os.chmod(RELAY_MOUNT, 0o700)
    os.chown(PRESERVE_MOUNT, uid, gid)
    os.chmod(PRESERVE_MOUNT, 0o755)
    # Remap staged absolute destinations onto PRESERVE_MOUNT.
    remapped = {}
    for source, dest in mapping.items():
        # dest is stage/preserve/pN... → /run/sct-f4-preserve/pN...
        suffix = dest[len(os.path.join(stage, "preserve")) :]
        remapped[source] = PRESERVE_MOUNT + suffix
    mapping = remapped

    relay = None
    stop_event = None
    if sock_path:
        relay_sock = os.path.join(RELAY_MOUNT, sock_name)
        if not os.path.exists(relay_sock):
            raise SystemExit("NETNS_PROXY_MOUNT")
        relay, stop_event = start_netns_pg_relay(relay_sock)

    rewritten = [rewrite_path(part, mapping) for part in command]
    env = {
        "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
        "HOME": os.environ.get("HOME", "/var/tmp"),
        "LC_ALL": "C",
        "NO_COLOR": "1",
        "SCT_F4_NETNS": "1",
        "SCT_F4_HARDENED": "1",
    }
    for key in (
        "SCT_F4_NODE24_BIN",
        "SCT_F4_ORPHAN_MARKER",
        "SCT_F4_ORPHAN_COOKIE",
        "SCT_F4_DECOY_SOCK",
        "SCT_F4_SIBLING_SOCK",
        "SCT_F4_ABSTRACT_NAME",
        "SCT_F4_STAGE_DIR",
        "SCT_F4_STAGE_TOKEN",
    ):
        if key in os.environ and len(os.environ[key]) <= 512:
            # Path-like values may be remapped onto the preserve mount; names/cookies stay literal.
            # SCT_F4_STAGE_DIR stays on the host-visible /var/tmp path (not under a cover).
            if key in ("SCT_F4_STAGE_DIR", "SCT_F4_STAGE_TOKEN"):
                env[key] = os.environ[key]
            elif key.endswith("_SOCK") or key.endswith("_MARKER") or key.endswith("_BIN"):
                env[key] = rewrite_path(os.environ[key], mapping)
            else:
                env[key] = os.environ[key]

    fixed = []
    for part in rewritten:
        if part.startswith("--allow-fs-read=") or part.startswith("--allow-fs-write="):
            flag, _, value = part.partition("=")
            new_value = rewrite_path(value, mapping)
            # Node permission model: a dangling --allow-fs-read=/tmp/<missing>
            # after the /tmp cover voids the entire /tmp grant. Drop unmapped
            # subpaths under covered mounts; keep the mount roots and remapped paths.
            if new_value == value and value not in ("/tmp", "/run", "/var/run"):
                if (
                    value.startswith("/tmp/")
                    or value.startswith("/run/")
                    or value.startswith("/var/run/")
                ):
                    if not (
                        new_value.startswith(PRESERVE_MOUNT)
                        or new_value.startswith(RELAY_MOUNT)
                    ):
                        continue
            fixed.append(flag + "=" + new_value)
        else:
            fixed.append(part)

    child_cmd = hardened_command(uid, gid, fixed)
    supervisor = ChildSupervisor(child_cmd, env)
    failure = None
    exit_code = 1

    def on_signal(signum, _frame):
        supervisor.kill_tree(signal.SIGKILL)
        raise SystemExit(128 + signum)

    signal.signal(signal.SIGTERM, on_signal)
    signal.signal(signal.SIGINT, on_signal)

    try:
        supervisor.start()
        exit_code = supervisor.wait()
        assert_no_residuals(supervisor, expect_relay_closed=False)
    except subprocess.TimeoutExpired:
        failure = SystemExit("NETNS_CHILD_TIMEOUT")
    except SystemExit as exc:
        failure = exc
    finally:
        supervisor.kill_tree(signal.SIGKILL)
        try:
            stop_relay(relay, stop_event)
        except SystemExit as exc:
            failure = exc
        try:
            assert_no_residuals(supervisor, expect_relay_closed=True)
        except SystemExit as exc:
            failure = exc
        # When supervise prepared SCT_F4_STAGE_DIR, the host supervisor owns final
        # removal after PID-ns teardown. Otherwise this process must clean up here.
        if not os.environ.get("SCT_F4_STAGE_DIR"):
            try:
                remove_stage_verified(stage)
            except SystemExit as exc:
                failure = exc

    if failure is not None:
        raise failure
    return exit_code


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv) or 0)
    except SystemExit as exc:
        if isinstance(exc.code, str):
            sys.stderr.write(exc.code + "\n")
            sys.exit(1)
        raise
