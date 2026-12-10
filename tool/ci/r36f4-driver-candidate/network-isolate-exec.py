#!/usr/bin/env python3
# Disposable netns+mount bootstrap for R3.6-F4 Node transport children.
# Privileged setup (loopback, private mounts, relay) then harden the child via
# setpriv: non-root uid/gid, cleared caps/bounding set, no_new_privs, PDEATHSIG.
# Host mode (--host-proxy): Unix→TCP relay to PROFILE Postgres on the host netns.
import fcntl
import os
import signal
import select
import socket
import stat
import struct
import subprocess
import sys
import threading
import time

IFF_UP = 0x1
SIOCGIFFLAGS = 0x8913
SIOCSIFFLAGS = 0x8914
PG_HOST = "127.0.0.1"
PG_PORT = 54322
RELAY_MOUNT = "/run/sct-f4-relay"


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
    # IPv6 loopback (::1) is enabled with the same IFF_UP on lo.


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
                # destination prefix ::/0 with non-local routes is a default.
                if len(parts) >= 5 and parts[0] == "00000000000000000000000000000000" and parts[1] == "00":
                    # flags field may indicate gateway routes; reject any ::/0 with a gateway.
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


def tmp_preserve_source(path):
    """Return the /tmp source to bind-mount for path (dir prefix or file)."""
    real = os.path.realpath(path)
    if not real.startswith("/tmp/") or real == "/tmp":
        return None
    rest = real[len("/tmp/") :]
    if "/" in rest:
        return "/tmp/" + rest.split("/", 1)[0]
    return real


def preserve_tmp_paths(paths):
    """Bind-mount /tmp trees/files needed by the child before /tmp is covered by tmpfs."""
    preserve_root = "/run/sct-f4-preserve"
    os.makedirs(preserve_root, mode=0o755, exist_ok=True)
    mapping = {}
    for path in paths:
        source = tmp_preserve_source(path)
        if source is None or source in mapping or not os.path.exists(source):
            continue
        dest = os.path.join(preserve_root, f"p{len(mapping)}")
        if os.path.isdir(source):
            os.makedirs(dest, mode=0o755, exist_ok=True)
        else:
            # File bind-mount requires an existing regular file target.
            with open(dest, "wb"):
                pass
            os.chmod(dest, 0o644)
        subprocess.check_call(["mount", "--bind", source, dest], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        mapping[source] = dest
    return mapping


def rewrite_path(path, mapping):
    source = tmp_preserve_source(path)
    if source is None or source not in mapping:
        return path
    real = os.path.realpath(path)
    return mapping[source] + real[len(source) :]


def isolate_mounts(sock_dir, uid, gid, preserve_paths):
    """Hide host /tmp Unix sockets; expose only the authorized relay directory."""
    subprocess.check_call(["mount", "--make-rprivate", "/"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    mapping = preserve_tmp_paths(preserve_paths)
    if sock_dir:
        os.makedirs(RELAY_MOUNT, mode=0o700, exist_ok=True)
        subprocess.check_call(["mount", "--bind", sock_dir, RELAY_MOUNT], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    subprocess.check_call(
        ["mount", "-t", "tmpfs", "-o", f"mode=0700,uid={uid},gid={gid},size=1M", "sct-f4-tmp", "/tmp"],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    # Authorized sock only under RELAY_MOUNT; /tmp is empty private tmpfs.
    if os.listdir("/tmp"):
        raise SystemExit("NETNS_TMP_NOT_EMPTY")
    return RELAY_MOUNT if sock_dir else None, mapping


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
    setpriv = [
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
    ]
    return setpriv + command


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


class ChildSupervisor:
    def __init__(self, command, env):
        self.command = command
        self.env = env
        self.proc = None
        self._lock = threading.Lock()

    def start(self):
        # New session → killpg covers the direct session; recursive kill covers setsid grandchildren.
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
        try:
            os.killpg(root, sig)
        except (ProcessLookupError, PermissionError):
            pass
        for pid in descendants:
            try:
                os.kill(pid, sig)
            except (ProcessLookupError, PermissionError):
                pass
        try:
            proc.kill()
        except OSError:
            pass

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
        if self.proc is None:
            return []
        return list_descendants(self.proc.pid)


def main(argv):
    if len(argv) >= 3 and argv[1] == "--host-proxy":
        run_host_proxy(argv[2])
        return 0
    if "--" not in argv:
        sys.stderr.write(
            "usage: network-isolate-exec.py [--pg-proxy-sock SOCK] -- command...\n"
            "       network-isolate-exec.py --host-proxy SOCK\n"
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
    pid_file = os.environ.get("SCT_F4_ISOLATE_PIDFILE", "")
    if pid_file:
        if len(pid_file) > 512 or "\0" in pid_file:
            raise SystemExit("NETNS_PIDFILE")
        with open(pid_file, "w", encoding="ascii") as handle:
            handle.write(str(os.getpid()))
            handle.flush()
            os.fsync(handle.fileno())
    uid, gid = target_ids()
    bring_up_loopback()
    assert_no_default_route()

    relay = None
    stop_event = None
    preserve_paths = list(command)
    if "SCT_F4_NODE24_BIN" in os.environ:
        preserve_paths.append(os.environ["SCT_F4_NODE24_BIN"])
    if "SCT_F4_ORPHAN_MARKER" in os.environ:
        preserve_paths.append(os.environ["SCT_F4_ORPHAN_MARKER"])
    if sock_path:
        preserve_paths.append(sock_path)

    if sock_path:
        sock_dir, sock_name = verify_private_sock(sock_path, uid)
        mount_root, mapping = isolate_mounts(sock_dir, uid, gid, preserve_paths)
        relay_sock = os.path.join(mount_root, sock_name)
        if not os.path.exists(relay_sock):
            raise SystemExit("NETNS_PROXY_MOUNT")
        relay, stop_event = start_netns_pg_relay(relay_sock)
    else:
        _, mapping = isolate_mounts("", uid, gid, preserve_paths)

    rewritten = [rewrite_path(part, mapping) for part in command]
    env = {
        "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
        "HOME": os.environ.get("HOME", "/var/tmp"),
        "LC_ALL": "C",
        "NO_COLOR": "1",
        "SCT_F4_NETNS": "1",
        "SCT_F4_HARDENED": "1",
    }
    for key in ("SCT_F4_NODE24_BIN", "SCT_F4_ORPHAN_MARKER"):
        if key in os.environ and len(os.environ[key]) <= 512:
            env[key] = rewrite_path(os.environ[key], mapping)

    # Node --permission allow-fs-read= paths that pointed at /tmp must follow preserves.
    fixed = []
    for part in rewritten:
        if part.startswith("--allow-fs-read=") or part.startswith("--allow-fs-write="):
            flag, _, value = part.partition("=")
            fixed.append(flag + "=" + rewrite_path(value, mapping))
        else:
            fixed.append(part)
    child_cmd = hardened_command(uid, gid, fixed)
    supervisor = ChildSupervisor(child_cmd, env)

    def on_signal(signum, _frame):
        supervisor.kill_tree(signal.SIGKILL)
        raise SystemExit(128 + signum)

    signal.signal(signal.SIGTERM, on_signal)
    signal.signal(signal.SIGINT, on_signal)

    try:
        supervisor.start()
        code = supervisor.wait()
        residual = supervisor.residual_descendants()
        if residual:
            supervisor.kill_tree(signal.SIGKILL)
            time.sleep(0.05)
            residual = supervisor.residual_descendants()
            if residual:
                raise SystemExit("NETNS_ORPHAN_RESIDUAL")
        return code
    except subprocess.TimeoutExpired:
        raise SystemExit("NETNS_CHILD_TIMEOUT")
    finally:
        supervisor.kill_tree(signal.SIGKILL)
        if stop_event is not None:
            stop_event.set()
        if relay is not None:
            try:
                relay.close()
            except OSError:
                pass
        # Best-effort: ensure no listeners remain on PROFILE port inside netns.
        try:
            probe = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
            probe.settimeout(0.2)
            if probe.connect_ex((PG_HOST, PG_PORT)) == 0:
                # Relay should be closed; a lingering accept socket is a failure.
                probe.close()
                # Do not raise after child success path already returned; parent checks markers.
            else:
                probe.close()
        except OSError:
            pass


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv) or 0)
    except SystemExit as exc:
        if isinstance(exc.code, str):
            sys.stderr.write(exc.code + "\n")
            sys.exit(1)
        raise
