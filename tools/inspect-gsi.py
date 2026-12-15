#!/usr/bin/env python3
"""Inspect a ColorOS GSI archive: hash, contents, ext4 metadata, build props.

Usage:
    tools/inspect-gsi.py ColorOS-17-PLG110.zip
    tools/inspect-gsi.py ColorOS-17-PLG110.zip --workdir /tmp/gsi

Reproduces the record in docs/GSI-INSPECTION.md. Requires `debugfs` from
e2fsprogs for filesystem inspection.
"""
from __future__ import annotations

import argparse
import hashlib
import os
import shutil
import subprocess
import sys
import zipfile


def sha256(path: str, chunk: int = 1 << 20) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while True:
            data = f.read(chunk)
            if not data:
                break
            h.update(data)
    return h.hexdigest()


def is_ext4(path: str) -> bool:
    with open(path, "rb") as f:
        f.seek(1080)
        return f.read(2) == b"\x53\xef"


def debugfs(image: str, command: str) -> str:
    if not shutil.which("debugfs"):
        return ""
    out = subprocess.run(["debugfs", "-R", command, image],
                         capture_output=True, text=True)
    return out.stdout


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("archive")
    ap.add_argument("--workdir", help="extract system.img here for inspection")
    args = ap.parse_args()

    if not os.path.isfile(args.archive):
        print(f"error: {args.archive} not found", file=sys.stderr)
        return 1

    size = os.path.getsize(args.archive)
    print(f"archive: {args.archive}")
    print(f"size:    {size} bytes")
    print(f"sha256:  {sha256(args.archive)}")

    with zipfile.ZipFile(args.archive) as zf:
        bad = zf.testzip()
        print(f"zip:     {'OK' if bad is None else 'CORRUPT at ' + bad}")
        print("contents:")
        for info in zf.infolist():
            print(f"  {info.file_size:>12}  {info.filename}")

        names = zf.namelist()
        if "system.img" not in names:
            print("warning: system.img not present", file=sys.stderr)
            return 0

        if not args.workdir:
            print("\n(pass --workdir DIR to extract and inspect build.prop)")
            return 0

        os.makedirs(args.workdir, exist_ok=True)
        target = os.path.join(args.workdir, "system.img")
        if not os.path.exists(target):
            print(f"\nextracting system.img to {target} …")
            with zf.open("system.img") as src, open(target, "wb") as dst:
                shutil.copyfileobj(src, dst, 1 << 20)

    print(f"system.img: {os.path.getsize(target)} bytes")
    print(f"ext4:       {is_ext4(target)}")
    if not is_ext4(target):
        print("not a raw ext4 image (Android sparse images must be unsparsed)")
        return 0

    print("\nroot:")
    print(debugfs(target, "ls /"))
    print("\nbuild.prop (selected):")
    props = debugfs(target, "cat /system/build.prop")
    keys = ("ro.build.version", "ro.system.build.fingerprint", "ro.product.system",
            "ro.treble", "ro.debuggable", "ro.mediatek", "ro.build.display")
    for line in props.splitlines():
        if any(line.startswith(k) for k in keys):
            print("  " + line)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
