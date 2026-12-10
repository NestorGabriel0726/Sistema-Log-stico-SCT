#!/usr/bin/env python3
# Disposable netns bootstrap for R3.6-F4 Node transport children.
# Assumes the process already entered an empty network namespace (unshare -n).
# Brings up loopback only, then execs the Node child. No routes off-host.
import fcntl
import os
import socket
import struct
import sys

IFF_UP = 0x1
SIOCGIFFLAGS = 0x8913
SIOCSIFFLAGS = 0x8914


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
    # Fail closed if a default IPv4 route appears inside the namespace.
    with open("/proc/net/route", "r", encoding="ascii") as handle:
        lines = handle.read().splitlines()
    for line in lines[1:]:
        parts = line.split()
        if len(parts) >= 2 and parts[1] == "00000000":
            raise SystemExit("NETNS_DEFAULT_ROUTE")


def main(argv):
    if "--" not in argv:
        sys.stderr.write("usage: network-isolate-exec.py -- command...\n")
        return 2
    index = argv.index("--")
    command = argv[index + 1 :]
    if not command:
        return 2
    bring_up_loopback()
    assert_no_default_route()
    env = os.environ.copy()
    env["SCT_F4_NETNS"] = "1"
    os.execvpe(command[0], command, env)


if __name__ == "__main__":
    sys.exit(main(sys.argv) or 0)
