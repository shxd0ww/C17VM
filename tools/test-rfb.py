#!/usr/bin/env python3
"""Validate the RFB 3.8 assumptions used by app/C17VM/VNCClient.swift.

Starts from an already-running QEMU with `-vnc 127.0.0.1:<display>`:

    qemu-system-aarch64 -M virt -device virtio-gpu-pci \
        -display none -vnc 127.0.0.1:5 -monitor none &
    tools/test-rfb.py --port 5905

Checks: protocol version, security type None, SecurityResult, ServerInit
layout, 32 bpp true-colour pixel format, and a Raw framebuffer update.
"""
from __future__ import annotations

import argparse
import socket
import struct
import sys


def read_exact(sock: socket.socket, n: int) -> bytes:
    buf = b""
    while len(buf) < n:
        chunk = sock.recv(n - len(buf))
        if not chunk:
            raise EOFError("connection closed")
        buf += chunk
    return buf


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=5905)
    ap.add_argument("--timeout", type=float, default=8.0)
    args = ap.parse_args()

    sock = socket.create_connection((args.host, args.port), timeout=args.timeout)
    sock.settimeout(args.timeout)

    version = read_exact(sock, 12)
    assert version.startswith(b"RFB 003.008"), version
    sock.sendall(b"RFB 003.008\n")

    count = read_exact(sock, 1)[0]
    assert count > 0, "server offered no security types"
    types = list(read_exact(sock, count))
    assert 1 in types, f"security type None not offered: {types}"
    sock.sendall(bytes([1]))

    result = struct.unpack(">I", read_exact(sock, 4))[0]
    assert result == 0, f"security result {result}"

    sock.sendall(bytes([1]))  # ClientInit, shared

    header = read_exact(sock, 24)
    width, height = struct.unpack(">HH", header[:4])
    bpp, depth, big_endian, true_colour = struct.unpack(">BBBB", header[4:8])
    red_max, green_max, blue_max = struct.unpack(">HHH", header[8:14])
    red_shift, green_shift, blue_shift = struct.unpack(">BBB", header[14:17])
    name_len = struct.unpack(">I", header[20:24])[0]
    name = read_exact(sock, name_len)

    assert width > 0 and height > 0
    assert bpp == 32 and depth == 24 and true_colour == 1, (bpp, depth, true_colour)
    assert (red_max, green_max, blue_max) == (255, 255, 255)

    sock.sendall(bytes([2, 0]) + struct.pack(">H", 2)
                 + struct.pack(">i", 0) + struct.pack(">i", -223))
    sock.sendall(bytes([3, 0]) + struct.pack(">HHHH", 0, 0, width, height))

    msg_type = read_exact(sock, 1)[0]
    assert msg_type == 0, f"expected FramebufferUpdate, got {msg_type}"
    read_exact(sock, 1)
    rects = struct.unpack(">H", read_exact(sock, 2))[0]
    assert rects > 0

    raw_rects = 0
    for _ in range(rects):
        x, y, w, h, encoding = struct.unpack(">HHHHi", read_exact(sock, 12))
        if encoding == 0:
            data = read_exact(sock, w * h * (bpp // 8))
            assert len(data) == w * h * (bpp // 8)
            raw_rects += 1
    assert raw_rects > 0, "no Raw rect received"

    sock.close()
    print(f"PASS: RFB 3.8, None auth, {width}x{height} {bpp}bpp, "
          f"shifts=({red_shift},{green_shift},{blue_shift}), "
          f"server={name!r}, raw rects={raw_rects}")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except AssertionError as exc:
        print(f"FAIL: {exc}", file=sys.stderr)
        raise SystemExit(1)
