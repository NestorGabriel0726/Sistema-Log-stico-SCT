#!/usr/bin/env python3
# Disposable netns bootstrap for R3.6-F4 Node transport children.
# Host mode (--host-proxy): Unix→TCP relay to PROFILE Postgres on the host netns.
# Netns mode: empty network namespace + loopback only; TCP 127.0.0.1:54322 is
# relayed through the host Unix socket so PROFILE stays immutable while off-host
# egress remains ENETUNREACH.
import fcntl
import os
import select
import socket
import struct
import subprocess
import sys
import threading

IFF_UP = 0x1
SIOCGIFFLAGS = 0x8913
SIOCSIFFLAGS = 0x8914
PG_HOST = "127.0.0.1"
PG_PORT = 54322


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

    def accept_loop():
        while True:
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

    threading.Thread(target=accept_loop, daemon=True).start()
    return server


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
    bring_up_loopback()
    assert_no_default_route()
    relay = None
    if sock_path:
        # Keep this process alive: the TCP relay threads must outlive the Node child.
        # Pass the socket path on argv — sudo env_reset would drop SCT_F4_PG_PROXY_SOCK.
        relay = start_netns_pg_relay(sock_path)
    env = os.environ.copy()
    env["SCT_F4_NETNS"] = "1"
    try:
        completed = subprocess.run(command, env=env, check=False)
        return completed.returncode
    finally:
        if relay is not None:
            try:
                relay.close()
            except OSError:
                pass


if __name__ == "__main__":
    sys.exit(main(sys.argv) or 0)
